# frozen_string_literal: true

require 'rails_helper'
require_relative '../../support/query_log'
require_relative '../../../lib/better_structure_sql/adapters/postgresql_adapter'

# Runs on a real server: what matters is what PostgreSQL records in pg_depend.
RSpec.describe BetterStructureSql::Adapters::Postgresql::Dependencies do
  let(:connection)   { ActiveRecord::Base.connection }
  let(:dependencies) { BetterStructureSql::Adapters::PostgresqlAdapter.new(connection).fetch_dependencies(connection) }

  before { skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i) }

  # Without statistics, as after a load, the planner takes a list of thousands for one row. An inner join became a nested
  # loop then, which read one side again for every row of the other
  it 'joins its long lists in a way that does not depend on statistics' do
    query = QueryLog.record(connection) { dependencies }.find { |sql| sql.include?('needed_type') }

    expect(connection.select_values("EXPLAIN #{query}").grep(/Full Join/).size).to eq(2)
  end

  describe 'views' do
    before do
      connection.execute(<<~SQL)
        CREATE TABLE deps_t (id integer PRIMARY KEY, name text);
        CREATE VIEW deps_base AS SELECT id, name FROM deps_t;
        CREATE VIEW deps_top AS SELECT id FROM deps_base;
        CREATE FUNCTION deps_f() RETURNS bigint LANGUAGE sql STABLE BEGIN ATOMIC SELECT count(*) FROM deps_top; END;
      SQL
    end

    it 'need the relations and routines of their query, not those of their other rules' do
      connection.execute(<<~SQL)
        CREATE RULE deps_update AS ON UPDATE TO deps_base DO INSTEAD
          UPDATE deps_t SET name = (SELECT max(id)::text FROM deps_top) WHERE id = OLD.id;
        CREATE RULE deps_insert AS ON INSERT TO deps_t DO ALSO SELECT deps_f();
      SQL

      expect(dependencies).to eq(
        'function:deps_f()' => ['relation:deps_top'],
        'relation:deps_base' => ['relation:deps_t'],
        'relation:deps_top' => ['relation:deps_base']
      )
    end

    it 'need their column defaults, which are nodes of their own; what names the view itself comes after it' do
      connection.execute(<<~SQL)
        ALTER VIEW deps_base ALTER COLUMN id SET DEFAULT deps_f();
        ALTER VIEW deps_base ALTER COLUMN name SET DEFAULT 'deps_base'::regclass::text;
      SQL

      expect(dependencies).to eq(
        'default:deps_base.id' => ['function:deps_f()'],
        'function:deps_f()' => ['relation:deps_top'],
        'relation:deps_base' => ['default:deps_base.id', 'relation:deps_t'],
        'relation:deps_top' => ['relation:deps_base']
      )
    end

    it 'need the indexes and statistics of a materialized view, which are nodes of their own' do
      connection.execute(<<~SQL)
        CREATE FUNCTION deps_i(integer) RETURNS integer LANGUAGE sql IMMUTABLE AS 'SELECT $1';
        CREATE FUNCTION deps_s(integer) RETURNS integer LANGUAGE sql IMMUTABLE AS 'SELECT $1';
        CREATE MATERIALIZED VIEW deps_m AS SELECT id FROM deps_top;
        CREATE INDEX deps_m_index ON deps_m (deps_i(id));
        CREATE STATISTICS deps_m_stats ON id, deps_s(id) FROM deps_m;
      SQL

      expect(dependencies).to include(
        'relation:deps_m' => ['relation:deps_top', 'view_index:deps_m_index', 'view_statistics:deps_m_stats'],
        'view_index:deps_m_index' => ['function:deps_i(integer)'],
        'view_statistics:deps_m_stats' => ['function:deps_s(integer)']
      )
    end
  end

  describe 'materialized views calling functions with a string body' do
    before do
      connection.execute(<<~SQL)
        CREATE MATERIALIZED VIEW deps_z AS SELECT 1 AS n;
        CREATE FUNCTION deps_f() RETURNS bigint LANGUAGE sql STABLE AS 'SELECT count(*) FROM public.deps_z';
        CREATE VIEW deps_v AS SELECT deps_f() AS n;
        CREATE MATERIALIZED VIEW deps_a AS SELECT n FROM deps_v;
      SQL
    end

    it 'need the views the body names, because they run the function when they are created' do
      expect(dependencies).to eq(
        'relation:deps_a' => ['relation:deps_v', 'relation:deps_z'],
        'relation:deps_v' => ['function:deps_f()']
      )
    end

    it 'need the functions and types a body names, whatever kind of body those have' do
      connection.execute(<<~SQL)
        CREATE TABLE deps_t (id integer);
        CREATE TYPE deps_late AS (one deps_t);
        CREATE FUNCTION deps_atomic() RETURNS bigint LANGUAGE sql STABLE BEGIN ATOMIC SELECT count(*) FROM deps_t; END;
        CREATE FUNCTION deps_text() RETURNS bigint LANGUAGE sql STABLE AS 'SELECT public.deps_atomic() + num_nulls(NULL::public.deps_late)';
        CREATE MATERIALIZED VIEW deps_b AS SELECT deps_text() AS n;
      SQL

      expect(dependencies['relation:deps_b']).to eq(['function:deps_atomic()', 'function:deps_text()', 'relation:deps_t', 'type:deps_late'])
    end

    it 'need a view the body names in quotes or in upper case' do
      connection.execute(<<~SQL)
        CREATE VIEW "deps My ""view" AS SELECT 1 AS n;
        CREATE FUNCTION deps_names() RETURNS bigint LANGUAGE sql STABLE AS 'SELECT count(*) FROM public."deps My ""view", public.Deps_Z';
        CREATE MATERIALIZED VIEW deps_b AS SELECT deps_names() AS n;
      SQL

      expect(dependencies['relation:deps_b']).to eq(['function:deps_names()', 'relation:deps My "view', 'relation:deps_z'])
    end

    it 'need the views read by the functions and views a body names' do
      connection.execute(<<~SQL)
        CREATE FUNCTION deps_calls_f() RETURNS bigint LANGUAGE plpgsql AS 'BEGIN RETURN (SELECT n + public.deps_f() FROM public.deps_v); END';
        CREATE MATERIALIZED VIEW deps_b AS SELECT deps_calls_f() AS n;
      SQL

      expect(dependencies['relation:deps_b']).to eq(['function:deps_calls_f()', 'function:deps_f()', 'relation:deps_v', 'relation:deps_z'])
    end

    it 'need the tables a body names, a partition through its root and the sequence of a column through its table' do
      connection.execute(<<~SQL)
        CREATE TABLE deps_t (id integer);
        CREATE TABLE deps_i (id integer GENERATED ALWAYS AS IDENTITY);
        CREATE TABLE deps_s (id serial);
        CREATE TABLE deps_parts (id integer) PARTITION BY RANGE (id);
        CREATE TABLE deps_part PARTITION OF deps_parts DEFAULT;
        CREATE FUNCTION deps_reads() RETURNS bigint LANGUAGE plpgsql STABLE
          AS 'BEGIN RETURN (SELECT count(*) FROM public.deps_t, public.deps_part, public.deps_i_id_seq, public.deps_s_id_seq); END';
        CREATE MATERIALIZED VIEW deps_b AS SELECT deps_reads() AS n;
      SQL

      expect(dependencies['relation:deps_b'])
        .to eq(['function:deps_reads()', 'relation:deps_i', 'relation:deps_parts', 'relation:deps_s', 'relation:deps_t'])
    end

    it 'do not need what another materialized view they read was made of' do
      connection.execute(<<~SQL)
        CREATE FUNCTION deps_plain() RETURNS bigint LANGUAGE sql STABLE AS 'SELECT 1';
        CREATE MATERIALIZED VIEW deps_b AS SELECT n + deps_plain() AS n FROM deps_a;
      SQL

      expect(dependencies['relation:deps_b']).to eq(['function:deps_plain()', 'relation:deps_a'])
    end

    it 'need what the functions of their indexes and of domain checks read, which run as well' do
      connection.execute(<<~SQL)
        CREATE FUNCTION deps_plus(integer) RETURNS bigint LANGUAGE sql IMMUTABLE AS 'SELECT count(*) + $1 FROM public.deps_z';
        CREATE DOMAIN deps_domain AS integer CHECK (deps_plus(VALUE) > 0);
        CREATE MATERIALIZED VIEW deps_b AS SELECT 1 AS n;
        CREATE INDEX deps_b_index ON deps_b (deps_plus(n));
        CREATE MATERIALIZED VIEW deps_c AS SELECT 1::deps_domain AS n;
      SQL

      expect(dependencies).to include(
        'relation:deps_b' => ['relation:deps_z', 'view_index:deps_b_index'],
        'relation:deps_c' => ['relation:deps_z', 'type:deps_domain']
      )
    end

    it 'need a view with a "$" in its name' do
      connection.execute(<<~SQL)
        CREATE VIEW deps_x$view AS SELECT 1 AS n;
        CREATE VIEW deps_y AS SELECT 1 AS n;
        CREATE FUNCTION deps_names() RETURNS bigint LANGUAGE plpgsql STABLE AS '
          DECLARE total bigint;
          BEGIN
            EXECUTE $q$SELECT count(*) FROM public.Deps_X$view, public.deps_y$q$ INTO total;
            RETURN total;
          END';
        CREATE MATERIALIZED VIEW deps_b AS SELECT deps_names() AS n;
      SQL

      expect(dependencies['relation:deps_b']).to eq(['function:deps_names()', 'relation:deps_x$view', 'relation:deps_y'])
    end

    it 'do not need what only a comment names, which could hide that this needs them' do
      connection.execute(<<~SQL)
        CREATE FUNCTION deps_commented() RETURNS bigint LANGUAGE sql STABLE AS '
          SELECT 1 -- for deps_y
          /* and /* once more */ deps_y */';
        CREATE MATERIALIZED VIEW deps_x AS SELECT deps_commented() AS n;
        CREATE FUNCTION deps_reads() RETURNS bigint LANGUAGE sql STABLE AS 'SELECT count(*) FROM public.deps_x';
        CREATE MATERIALIZED VIEW deps_y AS SELECT deps_reads() AS n;
      SQL

      expect(dependencies).to include('relation:deps_x' => ['function:deps_commented()'], 'relation:deps_y' => ['function:deps_reads()', 'relation:deps_x'])
    end

    it 'take for a comment only what is one' do
      connection.execute(<<~'SQL')
        CREATE FUNCTION deps_strings() RETURNS text LANGUAGE sql STABLE AS $body$
          SELECT '--' || E'\'--' || $$ ' -- $$ || $q$ -- $q$ || '/*' || "a--b" || n || '*/' FROM (SELECT 'x' AS "a--b", n FROM public.deps_z) AS z
        $body$;
        CREATE MATERIALIZED VIEW deps_b AS SELECT deps_strings() AS n;
      SQL

      expect(dependencies['relation:deps_b']).to eq(['function:deps_strings()', 'relation:deps_z'])
    end

    it 'keep the recorded order when a view named in the body needs them' do
      connection.execute("CREATE OR REPLACE FUNCTION deps_f() RETURNS bigint LANGUAGE sql STABLE AS $$ SELECT length('deps_top, deps_a')::bigint $$")
      connection.execute('CREATE VIEW deps_top AS SELECT n FROM deps_a')

      expect(dependencies['relation:deps_a']).to eq(['relation:deps_v'])
    end
  end

  describe 'types and routines' do
    it 'resolves arrays, row types and multiranges to the object that brings them' do
      connection.execute(<<~SQL)
        CREATE TYPE deps_enum AS ENUM ('a');
        CREATE TABLE deps_t (id integer);
        CREATE TYPE deps_range AS RANGE (subtype = text);
        CREATE TYPE deps_composite AS (kinds deps_enum[], one deps_t, many deps_t[], ranges deps_multirange);
        CREATE DOMAIN deps_domain AS deps_enum;
        CREATE FUNCTION deps_f(deps_domain[], VARIADIC deps_multirange[]) RETURNS SETOF deps_t LANGUAGE sql AS 'SELECT 1';
      SQL

      expect(dependencies).to include(
        'function:deps_f(deps_domain[], VARIADIC deps_multirange[])' => ['relation:deps_t', 'type:deps_domain', 'type:deps_range'],
        'type:deps_composite' => ['relation:deps_t', 'type:deps_enum', 'type:deps_range'],
        'type:deps_domain' => ['type:deps_enum']
      )
    end

    it 'finds the functions of domain defaults and checks and the types and functions of a range' do
      connection.execute(<<~SQL)
        CREATE FUNCTION deps_default() RETURNS text LANGUAGE sql IMMUTABLE AS 'SELECT ''a''';
        CREATE FUNCTION deps_check(text) RETURNS boolean LANGUAGE sql IMMUTABLE AS 'SELECT true';
        CREATE DOMAIN deps_domain AS text DEFAULT deps_default() CHECK (deps_check(VALUE));
        CREATE FUNCTION deps_diff(integer, integer) RETURNS float8 LANGUAGE sql IMMUTABLE AS 'SELECT 1.0::float8';
        CREATE TYPE deps_range AS RANGE (subtype = integer, subtype_diff = deps_diff);
      SQL

      expect(dependencies).to include(
        'check:deps_domain.deps_domain_check' => ['function:deps_check(text)'],
        'domain_default:deps_domain' => ['function:deps_default()'],
        'type:deps_domain' => ['check:deps_domain.deps_domain_check', 'domain_default:deps_domain'],
        'type:deps_range' => ['function:deps_diff(integer, integer)']
      )
    end

    it 'tells the default of a domain from its base type and collation, also when it needs the domain or a table' do
      connection.execute(<<~SQL)
        CREATE TYPE deps_enum AS ENUM ('a');
        CREATE TABLE deps_t (id integer);
        CREATE COLLATION deps_collation FROM "C";
        CREATE DOMAIN deps_base AS deps_enum[] DEFAULT ARRAY['a'::deps_enum];
        CREATE DOMAIN deps_text AS text COLLATE deps_collation DEFAULT num_nulls(NULL::deps_t)::text;
        CREATE DOMAIN deps_own AS integer;
        ALTER DOMAIN deps_own SET DEFAULT num_nulls(NULL::deps_own);
      SQL

      expect(dependencies).to include(
        'domain_default:deps_base' => ['type:deps_enum'],
        'type:deps_base' => ['domain_default:deps_base', 'type:deps_enum'],
        'domain_default:deps_text' => ['relation:deps_t'],
        'type:deps_text' => ['collation:deps_collation', 'domain_default:deps_text'],
        'domain_default:deps_own' => ['type:deps_own'],
        'type:deps_own' => ['domain_default:deps_own']
      )
    end

    it 'needs the range type of a constructor, which PostgreSQL creates with the type' do
      connection.execute(<<~SQL)
        CREATE TYPE deps_range AS RANGE (subtype = integer);
        CREATE DOMAIN deps_domain AS integer CHECK (VALUE <@ deps_range(1, 5));
      SQL

      expect(dependencies['check:deps_domain.deps_domain_check']).to eq(['function:deps_range(integer, integer)', 'type:deps_range'])
    end

    it 'finds the collations and text search objects of types, functions and other text search objects' do
      connection.execute(<<~SQL)
        CREATE COLLATION deps_collation FROM "C";
        CREATE DOMAIN deps_domain AS text COLLATE deps_collation;
        CREATE TYPE deps_composite AS (a text COLLATE deps_collation);
        CREATE TEXT SEARCH DICTIONARY deps_dictionary (TEMPLATE = simple);
        CREATE TEXT SEARCH CONFIGURATION deps_configuration (COPY = simple);
        ALTER TEXT SEARCH CONFIGURATION deps_configuration ALTER MAPPING FOR word WITH deps_dictionary;
        CREATE FUNCTION deps_f(text) RETURNS tsvector LANGUAGE sql IMMUTABLE
          BEGIN ATOMIC SELECT to_tsvector('deps_configuration', $1); END;
      SQL

      expect(dependencies).to eq(
        'function:deps_f(text)' => ['text_search_configuration:deps_configuration'],
        'text_search_configuration:deps_configuration' => ['text_search_dictionary:deps_dictionary'],
        'type:deps_composite' => ['collation:deps_collation'],
        'type:deps_domain' => ['collation:deps_collation']
      )
    end
  end

  # CREATE EXTENSION creates them, whatever they need, and the doctor would report a cycle among them
  it 'says nothing about what the objects of an extension need' do
    connection.execute(<<~SQL)
      CREATE EXTENSION citext;
      CREATE VIEW deps_v AS SELECT 1 AS n;
      CREATE FUNCTION deps_f(deps_v) RETURNS integer LANGUAGE sql IMMUTABLE AS 'SELECT 1';
      CREATE OR REPLACE VIEW deps_v AS SELECT 1 AS n, deps_f(NULL::deps_v) AS m;
      CREATE TABLE deps_t (v deps_v DEFAULT NULL::deps_v);
    SQL
    expect(dependencies.keys).to include('function:deps_f(deps_v)', 'relation:deps_v')

    connection.execute('ALTER EXTENSION citext ADD VIEW deps_v; ALTER EXTENSION citext ADD FUNCTION deps_f(deps_v)')

    needs = BetterStructureSql::Adapters::PostgresqlAdapter.new(connection).fetch_dependencies(connection)
    expect(needs.slice('function:deps_f(deps_v)', 'relation:deps_v')).to eq({})
    expect(needs['relation:deps_t']).to eq(['relation:deps_v'])
  end

  it 'lets a thesaurus wait for the dictionaries its options can name' do
    connection.execute(<<~SQL)
      CREATE TEXT SEARCH DICTIONARY deps_z (TEMPLATE = snowball, LANGUAGE = english);
      CREATE TEXT SEARCH DICTIONARY deps_a (TEMPLATE = thesaurus, DICTFILE = thesaurus_sample, DICTIONARY = deps_z);
      CREATE TEXT SEARCH DICTIONARY deps_b (TEMPLATE = thesaurus, DICTFILE = thesaurus_sample, DICTIONARY = deps_z);
    SQL

    expect(dependencies).to eq(
      'text_search_dictionary:deps_a' => ['text_search_dictionary:deps_z'],
      'text_search_dictionary:deps_b' => ['text_search_dictionary:deps_z']
    )
  end

  describe 'tables' do
    before do
      connection.execute(<<~SQL)
        CREATE TABLE deps_pair (a integer, b integer);
        CREATE FUNCTION deps_sum(deps_pair) RETURNS integer LANGUAGE sql IMMUTABLE AS 'SELECT $1.a + $1.b';
      SQL
    end

    it 'need their column types, parents and the functions CREATE TABLE cannot do without' do
      connection.execute(<<~SQL)
        CREATE TABLE deps_generated (p deps_pair, s integer GENERATED ALWAYS AS (deps_sum(p)) STORED);
        CREATE TABLE deps_child () INHERITS (deps_generated);
        CREATE TABLE deps_partitioned (p deps_pair) PARTITION BY LIST (deps_sum(p));
      SQL

      needs = ['function:deps_sum(deps_pair)', 'relation:deps_pair']
      expect(dependencies).to eq(
        'function:deps_sum(deps_pair)' => ['relation:deps_pair'],
        'relation:deps_child' => ['function:deps_sum(deps_pair)', 'relation:deps_generated', 'relation:deps_pair'],
        'relation:deps_generated' => needs,
        'relation:deps_partitioned' => needs
      )
    end

    # Its table is not in the dump, and the root is the same with and without it
    it 'do not need what only a foreign partition needs' do
      connection.execute(<<~SQL)
        CREATE FOREIGN DATA WRAPPER deps_wrapper;
        CREATE SERVER deps_server FOREIGN DATA WRAPPER deps_wrapper;
        CREATE FUNCTION deps_next() RETURNS integer LANGUAGE sql BEGIN ATOMIC SELECT max(a) FROM deps_pair; END;
        CREATE TABLE deps_parts (id integer, a integer DEFAULT 1) PARTITION BY LIST (id);
        CREATE FOREIGN TABLE deps_part PARTITION OF deps_parts (a DEFAULT deps_next(), CONSTRAINT deps_y CHECK (deps_sum(ROW(id, a)::deps_pair) > 0))
          DEFAULT SERVER deps_server;
      SQL

      expect(dependencies.keys).to eq(%w[function:deps_next() function:deps_sum(deps_pair)])
    end

    # That is the table whose statement creates it: a dump has nothing of the other schema
    it 'count a partition as its topmost ancestor in the schema' do
      connection.execute(<<~SQL)
        CREATE SCHEMA deps_other;
        CREATE FUNCTION deps_next() RETURNS integer LANGUAGE sql BEGIN ATOMIC SELECT max(a) FROM deps_pair; END;
        CREATE TABLE deps_other.deps_root (id integer, a integer) PARTITION BY LIST (id);
        CREATE TABLE deps_middle PARTITION OF deps_other.deps_root DEFAULT PARTITION BY LIST (a);
        CREATE TABLE deps_part PARTITION OF deps_middle (a DEFAULT deps_next()) DEFAULT;
      SQL

      expect(dependencies.except('function:deps_next()', 'function:deps_sum(deps_pair)')).to eq(
        'default:deps_middle.a' => ['function:deps_next()'], 'relation:deps_middle' => ['default:deps_middle.a']
      )
    end

    it 'need everything the expression of a generated column uses' do
      connection.execute(<<~SQL)
        CREATE VIEW deps_v AS SELECT 1 AS n;
        CREATE TYPE deps_type AS (n integer);
        CREATE COLLATION deps_collation FROM "C";
        CREATE TABLE deps_generated (
          t text,
          s integer GENERATED ALWAYS AS (num_nulls(NULL::deps_v, NULL::deps_type)) STORED,
          c boolean GENERATED ALWAYS AS (t < 'a' COLLATE deps_collation) STORED
        );
      SQL

      expect(dependencies['relation:deps_generated']).to eq(['collation:deps_collation', 'relation:deps_v', 'type:deps_type'])
    end

    it 'need exclusion constraints through nodes of their own, those of a partition through its root' do
      connection.execute(<<~SQL)
        CREATE TABLE deps_excluded (p deps_pair, CONSTRAINT deps_x EXCLUDE (deps_sum(p) WITH =));
        CREATE TABLE deps_parts (id integer, a integer, b integer) PARTITION BY LIST (id);
        CREATE TABLE deps_part PARTITION OF deps_parts DEFAULT;
        ALTER TABLE deps_part ADD CONSTRAINT deps_y EXCLUDE (deps_sum(ROW(a, b)::deps_pair) WITH =);
      SQL

      expect(dependencies).to eq(
        'check:deps_excluded.deps_x' => ['function:deps_sum(deps_pair)'],
        'check:deps_parts.deps_y' => ['function:deps_sum(deps_pair)', 'relation:deps_pair'],
        'function:deps_sum(deps_pair)' => ['relation:deps_pair'],
        'relation:deps_excluded' => ['check:deps_excluded.deps_x', 'relation:deps_pair'],
        'relation:deps_parts' => ['check:deps_parts.deps_y']
      )
    end

    it 'need defaults and checks through nodes of their own; indexes and statistics stand alone' do
      connection.execute(<<~SQL)
        CREATE FUNCTION deps_next() RETURNS integer LANGUAGE sql BEGIN ATOMIC SELECT max(a) + 1 FROM deps_pair; END;
        ALTER TABLE deps_pair ALTER COLUMN a SET DEFAULT deps_next();
        ALTER TABLE deps_pair ADD CONSTRAINT deps_positive CHECK (deps_sum(deps_pair.*) > 0);
        CREATE INDEX deps_index ON deps_pair (deps_sum(deps_pair.*));
        CREATE STATISTICS deps_statistics ON a, deps_sum(ROW(a, b)::deps_pair) FROM deps_pair;
      SQL

      expect(dependencies).to eq(
        'check:deps_pair.deps_positive' => ['function:deps_sum(deps_pair)'],
        'default:deps_pair.a' => ['function:deps_next()'],
        'function:deps_next()' => ['relation:deps_pair'],
        'function:deps_sum(deps_pair)' => ['relation:deps_pair'],
        'index:deps_index' => ['function:deps_sum(deps_pair)'],
        'relation:deps_pair' => ['check:deps_pair.deps_positive', 'default:deps_pair.a'],
        'statistics:deps_statistics' => ['function:deps_sum(deps_pair)', 'relation:deps_pair']
      )
    end

    it 'need the relations a default or check names as a constant, but not sequences or their own columns' do
      connection.execute(<<~SQL)
        CREATE SEQUENCE deps_sequence;
        CREATE VIEW deps_v AS SELECT 1 AS n;
        CREATE TABLE deps_a (
          pair regclass DEFAULT 'deps_pair'::regclass, sequence regclass DEFAULT 'deps_sequence'::regclass, id integer DEFAULT nextval('deps_sequence'),
          CONSTRAINT deps_check CHECK (pair <> 'deps_v'::regclass AND pair <> sequence)
        );
        ALTER TABLE deps_a ADD own regclass DEFAULT 'deps_a'::regclass;
      SQL

      expect(dependencies).to eq(
        'check:deps_a.deps_check' => ['relation:deps_v'],
        'default:deps_a.own' => ['relation:deps_a'],
        'default:deps_a.pair' => ['relation:deps_pair'],
        'function:deps_sum(deps_pair)' => ['relation:deps_pair'],
        'relation:deps_a' => ['check:deps_a.deps_check', 'default:deps_a.own', 'default:deps_a.pair']
      )
    end

    { 'an identity' => 'integer GENERATED ALWAYS AS IDENTITY', 'a serial' => 'serial' }.each do |kind, type|
      it "need the table whose #{kind} column has the sequence they name, unless it is their own" do
        connection.execute(<<~SQL)
          CREATE TABLE deps_owner (id #{type}, own bigint);
          ALTER TABLE deps_owner ALTER COLUMN own SET DEFAULT nextval('deps_owner_id_seq');
          CREATE TABLE deps_a (n bigint DEFAULT nextval('deps_owner_id_seq'), CHECK (n <> 'deps_owner_id_seq'::regclass::bigint));
          CREATE VIEW deps_v AS SELECT last_value FROM deps_owner_id_seq;
        SQL

        expect(dependencies).to eq(
          'check:deps_a.deps_a_n_check' => ['relation:deps_owner'],
          'default:deps_a.n' => ['relation:deps_owner'],
          'function:deps_sum(deps_pair)' => ['relation:deps_pair'],
          'relation:deps_a' => ['check:deps_a.deps_a_n_check', 'default:deps_a.n'],
          'relation:deps_v' => ['relation:deps_owner']
        )
      end
    end

    it 'need the relations that a generated column names, also on PostgreSQL 14' do
      connection.execute(<<~SQL)
        CREATE TABLE deps_owner (id serial, number integer GENERATED ALWAYS AS IDENTITY);
        CREATE TABLE deps_z (id integer);
        CREATE TABLE deps_a (r regclass, s boolean GENERATED ALWAYS AS (r = 'deps_owner_id_seq'::regclass) STORED);
        CREATE TABLE deps_b (r regclass, s boolean GENERATED ALWAYS AS (r = 'deps_owner_number_seq'::regclass) STORED);
        CREATE TABLE deps_c (r regclass, s boolean GENERATED ALWAYS AS (r = 'deps_z'::regclass) STORED);
      SQL

      expect(dependencies).to eq(
        'function:deps_sum(deps_pair)' => ['relation:deps_pair'],
        'relation:deps_a' => ['relation:deps_owner'],
        'relation:deps_b' => ['relation:deps_owner'],
        'relation:deps_c' => ['relation:deps_z']
      )
    end

    it 'need no table for a sequence that has a statement of its own' do
      connection.execute(<<~SQL)
        CREATE TABLE deps_owner (id serial);
        ALTER SEQUENCE deps_owner_id_seq CACHE 20;
        CREATE TABLE deps_a (n bigint DEFAULT nextval('deps_owner_id_seq'));
        CREATE VIEW deps_v AS SELECT last_value FROM deps_owner_id_seq;
      SQL

      expect(dependencies).to eq(
        'function:deps_sum(deps_pair)' => ['relation:deps_pair'],
        'relation:deps_v' => ['relation:deps_owner_id_seq']
      )
    end

    it 'count partitions as their root table, but not the sequences they own' do
      connection.execute(<<~SQL)
        CREATE TABLE deps_events (id bigserial, kind text) PARTITION BY LIST (kind);
        CREATE TABLE deps_events_a PARTITION OF deps_events FOR VALUES IN ('a') PARTITION BY RANGE (id);
        CREATE TABLE deps_events_a_1 PARTITION OF deps_events_a DEFAULT;
        CREATE TABLE deps_events_b (id bigserial, kind text);
        ALTER TABLE deps_events ATTACH PARTITION deps_events_b FOR VALUES IN ('b');
        CREATE FUNCTION deps_f() RETURNS SETOF deps_events_a_1 LANGUAGE sql BEGIN ATOMIC SELECT nextval('deps_events_id_seq'), 'a'; END;
        CREATE VIEW deps_v AS SELECT last_value FROM deps_events_b_id_seq;
      SQL

      expect(dependencies).to eq(
        'function:deps_f()' => ['relation:deps_events'],
        'function:deps_sum(deps_pair)' => ['relation:deps_pair'],
        'relation:deps_v' => ['relation:deps_events_b_id_seq']
      )
    end

    # As before 1.0: in front of all tables, a sequence cannot be part of a cycle
    it 'let the sequence of a table stand on its own when the table needs what uses it' do
      connection.execute(<<~SQL)
        CREATE TABLE deps_owner (id serial, other serial);
        CREATE VIEW deps_v AS SELECT last_value FROM deps_owner_id_seq;
        ALTER TABLE deps_owner ADD COLUMN last deps_v;
        CREATE TABLE deps_ring (id serial, n bigint);
        CREATE TABLE deps_other (id serial, n bigint DEFAULT nextval('deps_ring_id_seq'));
        ALTER TABLE deps_ring ALTER n SET DEFAULT nextval('deps_other_id_seq');
        CREATE TABLE deps_reader (id serial, n bigint);
        CREATE TABLE deps_plain (id serial);
        CREATE FUNCTION deps_f() RETURNS bigint LANGUAGE sql BEGIN ATOMIC SELECT max(n) + nextval('deps_plain_id_seq') FROM deps_reader; END;
        ALTER TABLE deps_reader ALTER n SET DEFAULT deps_f();
        CREATE VIEW deps_w AS SELECT last_value FROM deps_reader_id_seq;
      SQL
      adapter = BetterStructureSql::Adapters::PostgresqlAdapter.new(connection)
      needs, sequences, tables = adapter.with_dump_session(connection, 'public') do
        [adapter.fetch_dependencies(connection), adapter.fetch_sequences(connection), adapter.fetch_tables(connection)]
      end
      own = %w[deps_other_id_seq deps_owner_id_seq deps_ring_id_seq]

      expect(needs).to eq(
        'default:deps_reader.n' => ['function:deps_f()'],
        'function:deps_f()' => ['relation:deps_plain', 'relation:deps_reader'],
        'function:deps_sum(deps_pair)' => ['relation:deps_pair'],
        'relation:deps_owner' => ['relation:deps_v'],
        'relation:deps_reader' => ['default:deps_reader.n'],
        'relation:deps_v' => ['relation:deps_owner_id_seq'],
        'relation:deps_w' => ['relation:deps_reader']
      )
      expect(sequences.pluck(:name).grep(/\Adeps_/)).to eq(own)
      expect(tables.flat_map { |table| Array(table[:owned_sequences]).pluck(:sequence) }.grep(/\Adeps_/).sort).to eq(own)
      expect(tables.select { |table| table[:columns].any? { |column| column[:serial] } }.pluck(:name).grep(/\Adeps_/)).to eq(%w[deps_owner deps_plain deps_reader])
    end
  end

  it 'sorts names by byte, whatever the collation of the database' do
    connection.execute(<<~SQL)
      CREATE TABLE "deps_B" (id integer);
      CREATE TABLE deps_a (id integer);
      CREATE VIEW deps_v AS SELECT a.id FROM deps_a a, "deps_B" b;
    SQL

    expect(dependencies['relation:deps_v']).to eq(['relation:deps_B', 'relation:deps_a'])
  end
end
