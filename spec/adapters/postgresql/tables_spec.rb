# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../lib/better_structure_sql/adapters/postgresql_adapter'

# What the round trip (spec/fixtures/postgresql_round_trip/30_tables.sql) cannot show: tables that
# need another schema or an access method, and what must stay out of a dump. Everything is created
# in the transaction of the example.
RSpec.describe BetterStructureSql::Adapters::Postgresql::Tables do
  let(:connection) { ActiveRecord::Base.connection }
  let(:adapter)    { BetterStructureSql::Adapters::PostgresqlAdapter.new(connection) }

  before { skip 'requires a PostgreSQL DATABASE_URL' unless ActiveRecord::Base.connection.adapter_name.match?(/postg/i) }

  def table_sql(name)
    table = adapter.fetch_tables(connection).find { |candidate| candidate[:name] == name }
    BetterStructureSql::Generators::TableGenerator.new(BetterStructureSql::Configuration.new, adapter).generate(table)
  end

  def server_version
    connection.select_value('SHOW server_version_num').to_i
  end

  it 'qualifies types, collations and parents that live in another schema' do
    connection.execute(<<~SQL)
      CREATE SCHEMA tables_other;
      CREATE TYPE tables_other."Mood" AS ENUM ('ok');
      CREATE TYPE tables_other.person AS (name text);
      CREATE COLLATION tables_other.bytes FROM "C";
      CREATE TABLE tables_other.base (id integer DEFAULT 1, kind text);
      CREATE TABLE tables_other.parts (id integer DEFAULT 1, kind text) PARTITION BY LIST (kind);
      CREATE TABLE tables_moods (mood tables_other."Mood", name text COLLATE tables_other.bytes, code text COLLATE "C");
      CREATE TABLE tables_people OF tables_other.person;
      CREATE TABLE tables_child (extra integer) INHERITS (tables_other.base);
      ALTER TABLE tables_child ALTER id SET DEFAULT 2;
      CREATE TABLE tables_part PARTITION OF tables_other.parts FOR VALUES IN ('a');
      CREATE TABLE tables_part_order (kind text, id integer DEFAULT 1);
      ALTER TABLE tables_other.parts ATTACH PARTITION tables_part_order FOR VALUES IN ('b');
    SQL

    expect(table_sql('tables_moods')).to eq(<<~SQL.strip)
      CREATE TABLE IF NOT EXISTS "tables_moods" (
        "mood" tables_other."Mood",
        "name" text COLLATE tables_other.bytes,
        "code" text COLLATE "C"
      );
    SQL
    expect(table_sql('tables_people')).to eq('CREATE TABLE IF NOT EXISTS "tables_people" OF tables_other.person;')
    expect(table_sql('tables_child')).to eq(<<~SQL.strip)
      CREATE TABLE IF NOT EXISTS "tables_child" (
        "extra" integer
      ) INHERITS ("tables_other"."base");

      ALTER TABLE ONLY "tables_child" ALTER COLUMN "id" SET DEFAULT 2;
    SQL
    expect(table_sql('tables_part'))
      .to eq(%(CREATE TABLE IF NOT EXISTS "tables_part" PARTITION OF "tables_other"."parts" FOR VALUES IN ('a');))
    expect(table_sql('tables_part_order')).to eq(<<~SQL.strip)
      CREATE TABLE IF NOT EXISTS "tables_part_order" (
        "kind" text,
        "id" integer DEFAULT 1
      );

      ALTER TABLE ONLY "tables_other"."parts" ATTACH PARTITION "tables_part_order" FOR VALUES IN ('b');
    SQL
  end

  it 'keeps the access method, unless it is the default one or the one of the parent' do
    connection.execute(<<~SQL)
      CREATE ACCESS METHOD tables_heap TYPE TABLE HANDLER heap_tableam_handler;
      CREATE TABLE tables_other_method (id integer) USING tables_heap WITH (fillfactor=50);
      CREATE TABLE tables_default_method (id integer);
    SQL

    expect(table_sql('tables_other_method'))
      .to eq(%(CREATE TABLE IF NOT EXISTS "tables_other_method" (\n  "id" integer\n) USING "tables_heap" WITH (fillfactor=50);))
    expect(table_sql('tables_default_method')).to eq(%(CREATE TABLE IF NOT EXISTS "tables_default_method" (\n  "id" integer\n);))
  end

  it 'gives a partition its access method only when it is not the one CREATE TABLE picks' do
    skip 'partitioned tables have an access method from PostgreSQL 17 on' if server_version < 170_000

    connection.execute(<<~SQL)
      CREATE ACCESS METHOD tables_heap TYPE TABLE HANDLER heap_tableam_handler;
      CREATE TABLE tables_methods (id integer) PARTITION BY LIST (id) USING tables_heap;
      CREATE TABLE tables_methods_1 PARTITION OF tables_methods FOR VALUES IN (1);
      CREATE TABLE tables_methods_2 PARTITION OF tables_methods FOR VALUES IN (2) USING heap;
      CREATE TABLE tables_methods_3 (extra text, id integer) USING tables_heap;
      ALTER TABLE tables_methods_3 DROP COLUMN extra, ALTER id SET DEFAULT 3;
      ALTER TABLE tables_methods ATTACH PARTITION tables_methods_3 FOR VALUES IN (3);
      CREATE TABLE tables_methods_4 (id integer DEFAULT 4) USING heap;
      ALTER TABLE tables_methods ATTACH PARTITION tables_methods_4 FOR VALUES IN (4);
    SQL

    expect(table_sql('tables_methods')).to eq(<<~SQL.strip)
      CREATE TABLE IF NOT EXISTS "tables_methods" (
        "id" integer
      ) PARTITION BY LIST (id) USING "tables_heap";

      CREATE TABLE IF NOT EXISTS "tables_methods_1" PARTITION OF "tables_methods" FOR VALUES IN (1);

      CREATE TABLE IF NOT EXISTS "tables_methods_2" PARTITION OF "tables_methods" FOR VALUES IN (2) USING "heap";

      CREATE TABLE IF NOT EXISTS "tables_methods_3" (
        "id" integer DEFAULT 3
      ) USING "tables_heap";

      ALTER TABLE ONLY "tables_methods" ATTACH PARTITION "tables_methods_3" FOR VALUES IN (3);

      CREATE TABLE IF NOT EXISTS "tables_methods_4" (
        "id" integer DEFAULT 4
      );

      ALTER TABLE ONLY "tables_methods" ATTACH PARTITION "tables_methods_4" FOR VALUES IN (4);
    SQL
  end

  # PARTITION OF with a primary key gives the NOT NULL of its columns a generated name
  it 'creates a partition as a table of its own only when its primary key would lose a chosen NOT NULL name' do
    skip 'NOT NULL has a name from PostgreSQL 18 on' if server_version < 180_000

    connection.execute(<<~SQL)
      CREATE TABLE tables_plain (id integer NOT NULL, kind text CONSTRAINT "Chosen kind" NOT NULL) PARTITION BY LIST (kind);
      CREATE TABLE tables_plain_1 PARTITION OF tables_plain FOR VALUES IN ('1');
      ALTER TABLE tables_plain_1 ADD PRIMARY KEY (id);
      CREATE TABLE tables_keyed (id integer CONSTRAINT "Chosen key" NOT NULL PRIMARY KEY) PARTITION BY LIST (id);
      CREATE TABLE tables_keyed_1 PARTITION OF tables_keyed FOR VALUES IN (1);
      CREATE TABLE tables_named (id integer CONSTRAINT "Chosen" NOT NULL, kind text) PARTITION BY LIST (kind);
      CREATE TABLE tables_named_1 PARTITION OF tables_named FOR VALUES IN ('1');
      ALTER TABLE tables_named_1 ADD PRIMARY KEY (id);
      CREATE TABLE tables_unique (id integer CONSTRAINT "Chosen id" NOT NULL, UNIQUE (id)) PARTITION BY LIST (id);
      CREATE TABLE tables_unique_1 (LIKE tables_unique);
      ALTER TABLE tables_unique_1 ADD PRIMARY KEY (id);
      ALTER TABLE tables_unique ATTACH PARTITION tables_unique_1 FOR VALUES IN (1);
    SQL

    expect(table_sql('tables_plain')).to eq(<<~SQL.strip)
      CREATE TABLE IF NOT EXISTS "tables_plain" (
        "id" integer NOT NULL,
        "kind" text CONSTRAINT "Chosen kind" NOT NULL
      ) PARTITION BY LIST (kind);

      CREATE TABLE IF NOT EXISTS "tables_plain_1" PARTITION OF "tables_plain" (
        PRIMARY KEY ("id")
      ) FOR VALUES IN ('1');
    SQL
    expect(table_sql('tables_keyed')).to eq(<<~SQL.strip)
      CREATE TABLE IF NOT EXISTS "tables_keyed" (
        "id" integer CONSTRAINT "Chosen key" NOT NULL,
        PRIMARY KEY ("id")
      ) PARTITION BY LIST (id);

      CREATE TABLE IF NOT EXISTS "tables_keyed_1" PARTITION OF "tables_keyed" FOR VALUES IN (1);
    SQL
    expect(table_sql('tables_named')).to eq(<<~SQL.strip)
      CREATE TABLE IF NOT EXISTS "tables_named" (
        "id" integer CONSTRAINT "Chosen" NOT NULL,
        "kind" text
      ) PARTITION BY LIST (kind);

      CREATE TABLE IF NOT EXISTS "tables_named_1" (
        "id" integer CONSTRAINT "Chosen" NOT NULL,
        "kind" text,
        PRIMARY KEY ("id")
      );

      ALTER TABLE ONLY "tables_named" ATTACH PARTITION "tables_named_1" FOR VALUES IN ('1');
    SQL
    # A later ALTER TABLE adds this key, and that keeps the name
    expect(table_sql('tables_unique')).to eq(<<~SQL.strip)
      CREATE TABLE IF NOT EXISTS "tables_unique" (
        "id" integer CONSTRAINT "Chosen id" NOT NULL,
        CONSTRAINT "tables_unique_id_key" UNIQUE (id)
      ) PARTITION BY LIST (id);

      CREATE TABLE IF NOT EXISTS "tables_unique_1" PARTITION OF "tables_unique" FOR VALUES IN (1);

      ALTER TABLE "tables_unique_1" ADD CONSTRAINT "tables_unique_1_pkey" PRIMARY KEY ("id");
    SQL
  end

  # Every server we test with stamps each column with pg_attver=<number>, another one in every database
  it 'dumps the planner options of a column without the version stamp of the server' do
    connection.execute(<<~SQL)
      CREATE TABLE tables_options (plain integer, tuned integer);
      ALTER TABLE tables_options ALTER tuned SET (n_distinct = 5);
    SQL

    table = adapter.fetch_tables(connection).find { |candidate| candidate[:name] == 'tables_options' }

    expect(table[:column_settings]).to eq([{ column: 'tuned', options: 'n_distinct=5' }])
  end

  # "<table>_<columns>_key" exceeds 63 bytes here, so PostgreSQL shortens it to the same text for every partition
  it 'recognizes the keys PostgreSQL numbered because their generated names collide' do
    connection.execute(<<~SQL)
      CREATE TABLE tables_collisions_of_shortened_names (first_long_column_name integer, second_long_column_name integer,
        UNIQUE (first_long_column_name, second_long_column_name)) PARTITION BY LIST (second_long_column_name);
      CREATE TABLE tables_collisions_of_shortened_names_1 PARTITION OF tables_collisions_of_shortened_names FOR VALUES IN (1);
      CREATE TABLE tables_collisions_of_shortened_names_2 PARTITION OF tables_collisions_of_shortened_names FOR VALUES IN (2);
      CREATE TABLE tables_collisions_of_shortened_names_0 PARTITION OF tables_collisions_of_shortened_names FOR VALUES IN (0);
    SQL

    _, *partitions = table_sql('tables_collisions_of_shortened_names').split("\n\n")

    # _0 was created last: as the first partition of the dump it would get another number
    expect(partitions).to match([
      a_string_matching(/\ACREATE TABLE IF NOT EXISTS "tables_collisions_of_shortened_names_0" \(\n.*CONSTRAINT "\w+_key3" UNIQUE/m),
      'ALTER TABLE ONLY "tables_collisions_of_shortened_names" ATTACH PARTITION "tables_collisions_of_shortened_names_0" FOR VALUES IN (0);',
      'CREATE TABLE IF NOT EXISTS "tables_collisions_of_shortened_names_1" PARTITION OF "tables_collisions_of_shortened_names" FOR VALUES IN (1);',
      'CREATE TABLE IF NOT EXISTS "tables_collisions_of_shortened_names_2" PARTITION OF "tables_collisions_of_shortened_names" FOR VALUES IN (2);'
    ])
  end

  it 'spells checks, defaults and generated expressions the way PostgreSQL prints them after a reload' do
    connection.execute(<<~SQL)
      CREATE TABLE tables_expressions (
        mode varchar, n integer, during tsrange,
        listed boolean GENERATED ALWAYS AS (mode IN ('a', 'b') AND n BETWEEN 1 AND 2) STORED,
        picked boolean DEFAULT ('a'::varchar IN ('a', 'b')),
        CONSTRAINT tables_expressions_mode CHECK (mode IN ('a', 'b') OR mode IS NULL),
        CONSTRAINT tables_expressions_n CHECK (n BETWEEN 1 AND 5 AND n <> 3),
        CONSTRAINT tables_expressions_during EXCLUDE USING gist (during WITH &&) WHERE (mode IN ('a', 'b'))
      );
    SQL
    first = table_sql('tables_expressions')
    connection.execute('DROP TABLE tables_expressions')
    connection.execute(first)

    expect(table_sql('tables_expressions')).to eq(first)
    expect(first).to include(%{CONSTRAINT "tables_expressions_n" CHECK (((n >= 1) AND (n <= 5) AND (n <> 3)))})
  end

  it 'spells partition keys the way PostgreSQL prints them after a reload' do
    connection.execute(<<~SQL)
      CREATE TABLE tables_key (code varchar, n integer) PARTITION BY RANGE ((code IN ('a', 'b')), (n BETWEEN 1 AND 5 AND n <> 3));
    SQL
    first = table_sql('tables_key')
    connection.execute('DROP TABLE tables_key')
    connection.execute(first)

    expect(table_sql('tables_key')).to eq(first)
    expect(first).to end_with(
      "PARTITION BY RANGE ((((code)::text = ANY (ARRAY[('a'::character varying)::text, ('b'::character varying)::text]))), (((n >= 1) AND (n <= 5) AND (n <> 3))));"
    )
  end

  it 'reads any number of tables, partitions and children with the same queries' do
    count_queries = lambda do
      queries = 0
      counter = ->(*, payload) { queries += 1 unless payload[:name] == 'SCHEMA' }
      ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') do
        adapter.fetch_tables(connection)
        adapter.fetch_table_settings(connection)
      end
      queries
    end
    connection.execute('CREATE TABLE tables_first (id integer)')
    before = count_queries.call
    connection.execute(<<~SQL)
      CREATE TABLE tables_many (id integer, kind text) PARTITION BY LIST (id);
      CREATE TABLE tables_many_1 PARTITION OF tables_many FOR VALUES IN (1);
      CREATE TABLE tables_many_2 (kind text, id integer);
      ALTER TABLE tables_many ATTACH PARTITION tables_many_2 FOR VALUES IN (2);
      CREATE TABLE tables_first_child () INHERITS (tables_first);
      ALTER TABLE tables_first REPLICA IDENTITY FULL;
    SQL

    expect(count_queries.call).to eq(before)
    expect(before).to eq(7)
  end

  it 'names a column that a parent generates and the child does not: a load would make it a generated one' do
    connection.execute(<<~SQL)
      CREATE TABLE tables_first (id integer);
      CREATE TABLE tables_second (twice integer);
      CREATE TABLE tables_heir (twice integer) INHERITS (tables_first);
      ALTER TABLE tables_first ADD COLUMN twice integer GENERATED ALWAYS AS (id * 2) STORED;
    SQL
    expect { table_sql('tables_heir') }.to raise_error(BetterStructureSql::IntrospectionError, /"tables_heir"\."twice" is not generated/)

    connection.execute(<<~SQL)
      ALTER TABLE tables_first DROP COLUMN twice;
      ALTER TABLE tables_first ADD COLUMN twice integer;
      DROP TABLE tables_heir;
      CREATE TABLE tables_heir () INHERITS (tables_first, tables_second);
    SQL
    expect(table_sql('tables_heir')).to eq(%(CREATE TABLE IF NOT EXISTS "tables_heir" (\n\n) INHERITS ("tables_first", "tables_second");))

    connection.execute(<<~SQL)
      ALTER TABLE tables_first DROP COLUMN twice;
      ALTER TABLE tables_first ADD COLUMN twice integer GENERATED ALWAYS AS (id * 2) STORED;
    SQL
    expect { table_sql('tables_heir') }.to raise_error(BetterStructureSql::IntrospectionError, /"tables_heir"\."twice" is not generated/)
  end

  it 'restores an identity sequence of another type than its column, also with limits the column can hold' do
    connection.execute(<<~SQL)
      CREATE TABLE tables_wide (id integer GENERATED ALWAYS AS IDENTITY, small smallint GENERATED BY DEFAULT AS IDENTITY, fits integer GENERATED ALWAYS AS IDENTITY);
      ALTER SEQUENCE tables_wide_id_seq AS bigint START WITH 3000000000;
      ALTER SEQUENCE tables_wide_small_seq AS integer INCREMENT BY -2 MINVALUE -32769 MAXVALUE 32767;
      ALTER SEQUENCE tables_wide_fits_seq AS bigint MAXVALUE 2147483647;
    SQL
    sql = table_sql('tables_wide')

    expect(sql).to eq(<<~SQL.strip)
      CREATE TABLE IF NOT EXISTS "tables_wide" (
        "id" integer NOT NULL GENERATED ALWAYS AS IDENTITY,
        "small" smallint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
        "fits" integer NOT NULL GENERATED ALWAYS AS IDENTITY
      );

      ALTER SEQUENCE "tables_wide_id_seq" AS bigint START WITH 3000000000 MINVALUE 1 MAXVALUE 9223372036854775807 RESTART;

      ALTER SEQUENCE "tables_wide_small_seq" AS integer START WITH 1 INCREMENT BY -2 MINVALUE -32769 MAXVALUE 32767 RESTART;

      ALTER SEQUENCE "tables_wide_fits_seq" AS bigint START WITH 1 MINVALUE 1 MAXVALUE 2147483647 RESTART;
    SQL
    connection.execute("DROP TABLE tables_wide; #{sql}")
    expect(table_sql('tables_wide')).to eq(sql)
    expect(connection.select_value('SELECT last_value FROM tables_wide_id_seq')).to eq(3_000_000_000)
  end

  it 'names the column whose default the server returns as invalid text' do
    skip 'only PostgreSQL 14 stores half a character in a "char"' if server_version >= 150_000

    connection.execute(%(CREATE TABLE tables_letters (letter "char" DEFAULT 'é')))

    expect { table_sql('tables_letters') }
      .to raise_error(BetterStructureSql::IntrospectionError, /for column "tables_letters"\."letter": '\?'::"char"/)
  end

  it 'restores an identity sequence that is logged when its table is not' do
    skip 'sequences can be unlogged from PostgreSQL 15 on' if server_version < 150_000

    connection.execute(<<~SQL)
      CREATE UNLOGGED TABLE tables_unlogged (id bigint GENERATED ALWAYS AS IDENTITY);
      ALTER SEQUENCE tables_unlogged_id_seq SET LOGGED;
    SQL

    expect(table_sql('tables_unlogged').lines.last).to eq('ALTER SEQUENCE "tables_unlogged_id_seq" SET LOGGED;')
  end

  # PostgreSQL 14 cannot do anything else, and does not know SET LOGGED
  it 'says nothing about the identity sequence of an unlogged table' do
    connection.execute('CREATE UNLOGGED TABLE tables_unlogged (id bigint GENERATED ALWAYS AS IDENTITY)')

    expect(table_sql('tables_unlogged')).not_to include('ALTER SEQUENCE')
  end

  it 'lists the columns of a child in the order a reload gives them: those of the parents first, in their order' do
    connection.execute(<<~SQL)
      CREATE TABLE tables_first (a integer, b integer);
      CREATE TABLE tables_second (c integer, b integer);
      CREATE TABLE tables_heir (own integer, c integer, b integer, a integer);
      CREATE TABLE tables_heir_of_heir (a integer, late integer, own integer, b integer, c integer);
      ALTER TABLE tables_heir INHERIT tables_first, INHERIT tables_second;
      ALTER TABLE tables_heir_of_heir INHERIT tables_heir;
    SQL
    columns = adapter.fetch_tables(connection).to_h { |table| [table[:name], table[:columns].pluck(:name)] }

    expect(columns).to include('tables_heir' => %w[a b c own], 'tables_heir_of_heir' => %w[a b c own late])
  end

  it 'keeps the constraints of a child whose parent dropped them with the column, though PostgreSQL marks them as inherited' do
    connection.execute(<<~SQL)
      CREATE TABLE tables_drop_parent (a integer, b integer CONSTRAINT tables_drop_check CHECK (b > 0));
      CREATE TABLE tables_drop_other (b integer CONSTRAINT tables_drop_both CHECK (b > 1));
      CREATE TABLE tables_drop_child (b integer) INHERITS (tables_drop_parent);
      CREATE TABLE tables_drop_grandchild () INHERITS (tables_drop_child);
      CREATE TABLE tables_drop_two () INHERITS (tables_drop_parent, tables_drop_other);
      ALTER TABLE tables_drop_parent DROP COLUMN b;
    SQL

    expect(table_sql('tables_drop_child')).to eq(<<~SQL.strip)
      CREATE TABLE IF NOT EXISTS "tables_drop_child" (
        "b" integer,
        CONSTRAINT "tables_drop_check" CHECK ((b > 0))
      ) INHERITS ("tables_drop_parent");
    SQL
    expect(table_sql('tables_drop_grandchild')).to eq(%{CREATE TABLE IF NOT EXISTS "tables_drop_grandchild" (\n\n) INHERITS ("tables_drop_child");})
    expect(table_sql('tables_drop_two')).to eq(<<~SQL.strip)
      CREATE TABLE IF NOT EXISTS "tables_drop_two" (
        CONSTRAINT "tables_drop_check" CHECK ((b > 0))
      ) INHERITS ("tables_drop_parent", "tables_drop_other");
    SQL
  end

  it 'evens out parents that disagree about a column only while it creates their child' do
    connection.execute(<<~SQL)
      CREATE TABLE tables_even_a (v integer DEFAULT 1, body text);
      CREATE TABLE tables_even_b (v integer DEFAULT 1, body text);
      CREATE TABLE tables_even_child () INHERITS (tables_even_a, tables_even_b);
      ALTER TABLE ONLY tables_even_b ALTER v SET DEFAULT 2, ALTER body SET STORAGE EXTERNAL;
      ALTER TABLE ONLY tables_even_child ALTER v SET DEFAULT 3;
      CREATE TABLE tables_even_other () INHERITS (tables_even_b);
    SQL
    names = %w[tables_even_a tables_even_b tables_even_other tables_even_child]
    before = names.index_with { |name| table_sql(name) }

    expect(before['tables_even_child']).to eq(<<~SQL.strip)
      ALTER TABLE ONLY "tables_even_b" ALTER COLUMN "v" DROP DEFAULT;

      ALTER TABLE ONLY "tables_even_b" ALTER COLUMN "body" SET STORAGE EXTENDED;

      CREATE TABLE IF NOT EXISTS "tables_even_child" (

      ) INHERITS ("tables_even_a", "tables_even_b");

      ALTER TABLE ONLY "tables_even_b" ALTER COLUMN "v" SET DEFAULT 2;

      ALTER TABLE ONLY "tables_even_b" ALTER COLUMN "body" SET STORAGE EXTERNAL;

      ALTER TABLE ONLY "tables_even_child" ALTER COLUMN "v" SET DEFAULT 3;
    SQL
    connection.execute("DROP TABLE tables_even_child; #{before['tables_even_child']}")
    expect(names.index_with { |name| table_sql(name) }).to eq(before)
  end

  it 'lists the settings of inherited columns in the same order after the columns moved in a reload' do
    connection.execute(<<~SQL)
      CREATE TABLE tables_moved_a ();
      CREATE TABLE tables_moved_b (s text);
      CREATE TABLE tables_moved_child () INHERITS (tables_moved_a, tables_moved_b);
      ALTER TABLE tables_moved_a ADD COLUMN t text;
      ALTER TABLE tables_moved_child ALTER COLUMN t SET STATISTICS 0, ALTER COLUMN s SET STATISTICS 10;
    SQL
    before = table_sql('tables_moved_child')
    expect(before.scan(/ALTER COLUMN "(.)"/).flatten).to eq(%w[s t])

    connection.execute("DROP TABLE tables_moved_child; #{before}")

    expect(connection.columns('tables_moved_child').map(&:name)).to eq(%w[t s])
    expect(table_sql('tables_moved_child')).to eq(before)
  end

  it 'treats a replica identity whose index is gone like NOTHING, as PostgreSQL does' do
    connection.execute(<<~SQL)
      CREATE TABLE tables_identity (id integer NOT NULL);
      CREATE UNIQUE INDEX tables_identity_id ON tables_identity (id);
      ALTER TABLE tables_identity REPLICA IDENTITY USING INDEX tables_identity_id;
      DROP INDEX tables_identity_id;
    SQL

    expect(adapter.fetch_table_settings(connection)).to include(table: 'tables_identity', replica_identity: 'NOTHING')
  end
end
