# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../lib/better_structure_sql/adapters/postgresql_adapter'

# Runs on a real server: what matters is what PostgreSQL records in pg_depend.
RSpec.describe BetterStructureSql::Adapters::Postgresql::Dependencies do
  let(:connection)   { ActiveRecord::Base.connection }
  let(:dependencies) { BetterStructureSql::Adapters::PostgresqlAdapter.new(connection).fetch_dependencies(connection) }

  before { skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i) }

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

    it 'need what the indexes and statistics of a materialized view call' do
      connection.execute(<<~SQL)
        CREATE FUNCTION deps_i(integer) RETURNS integer LANGUAGE sql IMMUTABLE AS 'SELECT $1';
        CREATE FUNCTION deps_s(integer) RETURNS integer LANGUAGE sql IMMUTABLE AS 'SELECT $1';
        CREATE MATERIALIZED VIEW deps_m AS SELECT id FROM deps_top;
        CREATE INDEX deps_m_index ON deps_m (deps_i(id));
        CREATE STATISTICS deps_m_stats ON id, deps_s(id) FROM deps_m;
      SQL

      expect(dependencies['relation:deps_m']).to eq(['function:deps_i(integer)', 'function:deps_s(integer)', 'relation:deps_top'])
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

    it 'need the tables a body names, a partition through its root and an identity sequence through its table' do
      connection.execute(<<~SQL)
        CREATE TABLE deps_t (id integer);
        CREATE TABLE deps_i (id integer GENERATED ALWAYS AS IDENTITY);
        CREATE TABLE deps_parts (id integer) PARTITION BY RANGE (id);
        CREATE TABLE deps_part PARTITION OF deps_parts DEFAULT;
        CREATE FUNCTION deps_reads() RETURNS bigint LANGUAGE plpgsql STABLE
          AS 'BEGIN RETURN (SELECT count(*) FROM public.deps_t, public.deps_part, public.deps_i_id_seq); END';
        CREATE MATERIALIZED VIEW deps_b AS SELECT deps_reads() AS n;
      SQL

      expect(dependencies['relation:deps_b']).to eq(['function:deps_reads()', 'relation:deps_i', 'relation:deps_parts', 'relation:deps_t'])
    end

    it 'do not need what another materialized view they read was made of' do
      connection.execute(<<~SQL)
        CREATE FUNCTION deps_plain() RETURNS bigint LANGUAGE sql STABLE AS 'SELECT 1';
        CREATE MATERIALIZED VIEW deps_b AS SELECT n + deps_plain() AS n FROM deps_a;
      SQL

      expect(dependencies['relation:deps_b']).to eq(['function:deps_plain()', 'relation:deps_a'])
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
        'type:deps_domain' => ['function:deps_check(text)', 'function:deps_default()'],
        'type:deps_range' => ['function:deps_diff(integer, integer)']
      )
    end

    it 'needs the range type of a constructor, which PostgreSQL creates with the type' do
      connection.execute(<<~SQL)
        CREATE TYPE deps_range AS RANGE (subtype = integer);
        CREATE DOMAIN deps_domain AS integer CHECK (VALUE <@ deps_range(1, 5));
      SQL

      expect(dependencies['type:deps_domain']).to eq(['function:deps_range(integer, integer)', 'type:deps_range'])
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
        CREATE TABLE deps_excluded (p deps_pair, EXCLUDE (deps_sum(p) WITH =));
      SQL

      needs = ['function:deps_sum(deps_pair)', 'relation:deps_pair']
      expect(dependencies).to eq(
        'function:deps_sum(deps_pair)' => ['relation:deps_pair'],
        'relation:deps_child' => ['function:deps_sum(deps_pair)', 'relation:deps_generated', 'relation:deps_pair'],
        'relation:deps_excluded' => needs,
        'relation:deps_generated' => needs,
        'relation:deps_partitioned' => needs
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

    it 'need the table whose identity column has the sequence they name, unless it is their own' do
      connection.execute(<<~SQL)
        CREATE TABLE deps_identity (id integer GENERATED ALWAYS AS IDENTITY, own bigint);
        ALTER TABLE deps_identity ALTER COLUMN own SET DEFAULT nextval('deps_identity_id_seq');
        CREATE TABLE deps_a (n bigint DEFAULT nextval('deps_identity_id_seq'), CHECK (n <> 'deps_identity_id_seq'::regclass::bigint));
        CREATE VIEW deps_v AS SELECT last_value FROM deps_identity_id_seq;
      SQL

      expect(dependencies).to eq(
        'check:deps_a.deps_a_n_check' => ['relation:deps_identity'],
        'default:deps_a.n' => ['relation:deps_identity'],
        'function:deps_sum(deps_pair)' => ['relation:deps_pair'],
        'relation:deps_a' => ['check:deps_a.deps_a_n_check', 'default:deps_a.n'],
        'relation:deps_v' => ['relation:deps_identity']
      )
    end

    it 'count partitions as their root table, and sequences only for routines' do
      connection.execute(<<~SQL)
        CREATE TABLE deps_events (id bigserial, kind text) PARTITION BY LIST (kind);
        CREATE TABLE deps_events_a PARTITION OF deps_events FOR VALUES IN ('a') PARTITION BY RANGE (id);
        CREATE TABLE deps_events_a_1 PARTITION OF deps_events_a DEFAULT;
        CREATE FUNCTION deps_f() RETURNS SETOF deps_events_a_1 LANGUAGE sql
          BEGIN ATOMIC SELECT nextval('deps_events_id_seq'), 'a'; END;
      SQL

      expect(dependencies).to eq(
        'function:deps_f()' => ['relation:deps_events', 'relation:deps_events_id_seq'],
        'function:deps_sum(deps_pair)' => ['relation:deps_pair']
      )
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
