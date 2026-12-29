# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../lib/better_structure_sql/adapters/postgresql_adapter'
require_relative '../../support/query_log'

RSpec.describe BetterStructureSql::Adapters::Postgresql::Sequences do
  let(:connection) { ActiveRecord::Base.connection }
  let(:sequences) do
    BetterStructureSql::Adapters::PostgresqlAdapter.new(connection).fetch_sequences(connection)
                                                   .select { |sequence| sequence[:name].start_with?('search_') }
  end

  before { skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i) }

  def supports_unlogged_sequences?
    connection.select_value('SHOW server_version_num').to_i >= 150_000
  end

  it 'returns the definition of a sequence, never its current value' do
    connection.execute('CREATE SEQUENCE search_seq AS integer START WITH 5 INCREMENT BY 2 MINVALUE 3 MAXVALUE 99 CACHE 4 CYCLE')
    connection.execute("SELECT nextval('search_seq'), setval('search_seq', 41)")

    expect(sequences).to eq([
      { name: 'search_seq', schema: 'public', unlogged: false, data_type: 'integer', start_value: 5, increment: 2,
        min_value: 3, max_value: 99, cache_size: 4, cycle: true }
    ])
  end

  it 'returns the limits of a descending sequence' do
    connection.execute('CREATE SEQUENCE search_countdown_seq INCREMENT BY -1')

    expect(sequences).to contain_exactly(
      a_hash_including(start_value: -1, increment: -1, min_value: -9_223_372_036_854_775_808, max_value: -1)
    )
  end

  it 'marks unlogged sequences, including the serial sequence of an unlogged table' do
    skip 'requires PostgreSQL 15' unless supports_unlogged_sequences?
    connection.execute(<<~SQL)
      CREATE UNLOGGED SEQUENCE search_alone_seq;
      CREATE UNLOGGED TABLE search_cache (id serial);
      ALTER SEQUENCE search_cache_id_seq CACHE 5;
    SQL

    expect(sequences.pluck(:name, :unlogged)).to eq([['search_alone_seq', true], ['search_cache_id_seq', true]])
  end

  it 'skips the sequence of a serial column, which its table says, and keeps any other sequence of a table' do
    adapter = BetterStructureSql::Adapters::PostgresqlAdapter.new(connection)
    connection.execute('CREATE TABLE search_people (id bigserial, number serial, other smallserial); ALTER SEQUENCE search_people_number_seq START 5')
    table = adapter.fetch_tables(connection).find { |candidate| candidate[:name] == 'search_people' }

    expect(sequences.pluck(:name)).to eq(%w[search_people_number_seq])
    expect(table[:owned_sequences]).to eq([{ sequence: 'search_people_number_seq', column: 'number' }])
    expect(table[:columns].to_h { |column| [column[:name], column[:serial]] }).to eq('id' => 'bigserial', 'number' => nil, 'other' => 'smallserial')
  end

  it 'keeps a second sequence of a serial column, whose own one still comes with the table' do
    connection.execute(<<~SQL)
      CREATE TABLE search_people (id bigserial);
      CREATE SEQUENCE search_a_second OWNED BY search_people.id;
      CREATE SEQUENCE search_z_second OWNED BY search_people.id;
    SQL
    adapter = BetterStructureSql::Adapters::PostgresqlAdapter.new(connection)
    table = adapter.fetch_tables(connection).find { |candidate| candidate[:name] == 'search_people' }

    expect(sequences.pluck(:name)).to eq(%w[search_a_second search_z_second])
    expect(table[:owned_sequences].pluck(:sequence)).to eq(%w[search_a_second search_z_second])
    expect(table[:columns].first[:serial]).to eq('bigserial')
  end

  it 'reads the sequences once for a dump, and again for tables that are fetched on their own' do
    connection.execute('CREATE TABLE search_people (id bigserial)')
    adapter = BetterStructureSql::Adapters::PostgresqlAdapter.new(connection)
    serial = -> { adapter.fetch_tables(connection).find { |table| table[:name] == 'search_people' }[:columns].first[:serial] }
    queries = QueryLog.record(connection) do
      adapter.with_dump_session(connection, 'public') do
        adapter.fetch_sequences(connection)
        expect(serial.call).to eq('bigserial')
      end
    end
    expect(queries.grep(/like_serial/).size).to eq(1)

    adapter.fetch_sequences(connection)
    connection.execute('ALTER SEQUENCE search_people_id_seq CYCLE')
    expect(serial.call).to be_nil
  end

  # The other conditions have a table each in spec/fixtures/postgresql_round_trip/32_tables_serial.sql
  it 'keeps a sequence that something else uses, unless it is a partition or a child of the table' do
    connection.execute(<<~SQL)
      CREATE TABLE search_shared (id bigserial);
      CREATE TABLE search_user (id bigint DEFAULT nextval('search_shared_id_seq'));
      CREATE TABLE search_parent (id bigserial);
      CREATE TABLE search_child () INHERITS (search_parent);
      CREATE TABLE search_grandchild (note text) INHERITS (search_child);
    SQL

    expect(sequences.pluck(:name)).to eq(%w[search_shared_id_seq])
  end

  describe 'something else that uses the sequence of a serial column' do
    before do
      connection.execute(<<~SQL)
        CREATE TABLE search_owner (id bigserial, name regclass);
        CREATE SCHEMA search_other;
        CREATE FOREIGN DATA WRAPPER search_wrapper;
        CREATE SERVER search_server FOREIGN DATA WRAPPER search_wrapper;
      SQL
    end

    value = "nextval('search_owner_id_seq')"
    constant = "'search_owner_id_seq'::regclass"
    body = "() RETURNS bigint LANGUAGE sql BEGIN ATOMIC SELECT #{value}; END"

    # The dump would change with them, and change back when it is loaded
    {
      'a temporary table' => 'CREATE TEMP TABLE search_owner (LIKE public.search_owner INCLUDING DEFAULTS)',
      'a temporary view' => 'CREATE TEMP VIEW search_user AS SELECT last_value FROM search_owner_id_seq',
      'a table of another schema' => 'CREATE TABLE search_other.search_owner (LIKE search_owner INCLUDING ALL)',
      'a check of another schema' => "CREATE TABLE search_other.t (name regclass CHECK (name <> #{constant}))",
      'a view of another schema' => 'CREATE VIEW search_other.v AS SELECT last_value FROM search_owner_id_seq',
      'a materialized view of another schema' => 'CREATE MATERIALIZED VIEW search_other.v AS SELECT last_value FROM search_owner_id_seq',
      'a function of another schema' => "CREATE FUNCTION search_other.f#{body}",
      'a domain of another schema' => "CREATE DOMAIN search_other.d AS bigint DEFAULT #{value} CHECK (VALUE <> #{constant}::oid::bigint)",
      'a foreign table' => "CREATE FOREIGN TABLE search_user (id bigint DEFAULT #{value}) SERVER search_server",
      'a table of an extension' => "CREATE TABLE search_user (id bigint DEFAULT #{value}); ALTER EXTENSION plpgsql ADD TABLE search_user",
      'a view of an extension' => 'CREATE VIEW search_user AS SELECT last_value FROM search_owner_id_seq; ALTER EXTENSION plpgsql ADD VIEW search_user',
      'a function of an extension' => "CREATE FUNCTION search_user#{body}; ALTER EXTENSION plpgsql ADD FUNCTION search_user()",
      'a domain of an extension' => "CREATE DOMAIN search_user AS bigint DEFAULT #{value}; ALTER EXTENSION plpgsql ADD DOMAIN search_user"
    }.each do |user, sql|
      it "does not count when it is #{user}, which the dump does not contain" do
        connection.execute(sql)

        expect(sequences).to eq([])
      end
    end

    {
      'a policy' => "CREATE POLICY p ON search_owner USING (name <> #{constant})",
      'a rule' => "CREATE RULE r AS ON DELETE TO search_owner DO ALSO SELECT #{value}",
      'a trigger' => "CREATE TRIGGER t BEFORE UPDATE ON search_owner FOR EACH ROW WHEN (OLD.name <> #{constant}) EXECUTE FUNCTION suppress_redundant_updates_trigger()",
      'an index' => "CREATE INDEX i ON search_owner (id) WHERE name <> #{constant}",
      'extended statistics' => "CREATE STATISTICS s ON (name = #{constant}), id FROM search_owner"
    }.each do |user, sql|
      it "does not count when it is #{user}, which comes after the tables" do
        connection.execute(sql)

        expect(sequences).to eq([])
      end
    end

    it 'does not count when it is a publication' do
      skip 'PostgreSQL 14 has no row filters' if connection.select_value('SHOW server_version_num').to_i < 150_000
      connection.execute("CREATE PUBLICATION p FOR TABLE search_owner WHERE (name <> 'search_owner_id_seq'::regclass)")

      expect(sequences).to eq([])
    end

    {
      'the default of another column' => "ALTER TABLE search_owner ADD other bigint DEFAULT #{value}",
      'the default of another table' => "CREATE TABLE search_user (id bigint DEFAULT #{value})",
      'the default of a view' => "CREATE VIEW search_user AS SELECT 1::bigint AS id; ALTER VIEW search_user ALTER id SET DEFAULT #{value}",
      'a check' => "CREATE TABLE search_user (name regclass CHECK (name <> #{constant}))",
      'an exclusion constraint' => "CREATE TABLE search_user (id bigint, name regclass, EXCLUDE (id WITH =) WHERE (name <> #{constant}))",
      'a partition key' => "CREATE TABLE search_user (name regclass) PARTITION BY LIST ((name = #{constant}))",
      'a view' => 'CREATE VIEW search_user AS SELECT last_value FROM search_owner_id_seq',
      'a materialized view' => 'CREATE MATERIALIZED VIEW search_user AS SELECT last_value FROM search_owner_id_seq',
      'the index of a materialized view' => "CREATE MATERIALIZED VIEW search_user AS SELECT name FROM search_owner; CREATE INDEX ON search_user (name) WHERE name <> #{constant}",
      'the statistics of a materialized view' =>
        "CREATE MATERIALIZED VIEW search_user AS SELECT name, id FROM search_owner; CREATE STATISTICS s ON (name = #{constant}), id FROM search_user",
      'a function body' => "CREATE FUNCTION search_user#{body}",
      'the default of an argument' => "CREATE FUNCTION search_user(n bigint DEFAULT #{value}) RETURNS bigint LANGUAGE sql AS 'SELECT n'",
      'the default of a domain' => "CREATE DOMAIN search_user AS bigint DEFAULT #{value}",
      'the check of a domain' => "CREATE DOMAIN search_user AS regclass CHECK (VALUE <> #{constant})"
    }.each do |user, sql|
      it "keeps the sequence when it is #{user}, which can come before the table" do
        connection.execute(sql)

        expect(sequences.pluck(:name)).to eq(%w[search_owner_id_seq])
      end
    end
  end

  # In a transaction that has just created everything, as after a load, the planner takes a list of hundreds for one row
  it 'does not read the other sequences again for each one when the server has no statistics' do
    connection.execute(<<~SQL)
      CREATE SCHEMA search_other;
      CREATE TABLE search_parts (id bigserial, n integer) PARTITION BY LIST (n);
      DO $$ BEGIN FOR i IN 1..400 LOOP
        EXECUTE format('CREATE TABLE search_t%1$s (id bigserial); CREATE TABLE search_other.t%1$s (LIKE search_t%1$s INCLUDING ALL)', i);
        EXECUTE format('CREATE TABLE search_part_%1$s PARTITION OF search_parts FOR VALUES IN (%1$s)', i);
      END LOOP; END $$;
    SQL
    query = QueryLog.record(connection) { expect(sequences).to eq([]) }.sole
    rows_read = lambda do |node|
      removed = node.values_at('Actual Rows', 'Rows Removed by Filter', 'Rows Removed by Join Filter', 'Rows Removed by Index Recheck').compact.sum
      (removed * node['Actual Loops']) + node.fetch('Plans', []).sum(&rows_read)
    end
    plan = JSON.parse(connection.select_value("EXPLAIN (ANALYZE, FORMAT JSON) #{query}")).first['Plan']

    expect(rows_read.call(plan)).to be < 250 * 400
  end

  it 'keeps the sequence of a serial column whose table an extension owns, because the dump lacks that table' do
    connection.execute(<<~SQL)
      CREATE EXTENSION IF NOT EXISTS unaccent;
      CREATE TABLE search_packaged (id bigserial);
      ALTER EXTENSION unaccent ADD TABLE search_packaged;
    SQL

    expect(sequences.pluck(:name)).to eq(%w[search_packaged_id_seq])
  end

  it 'keeps the sequence of a serial column of a foreign table, because the dump lacks that table' do
    connection.execute(<<~SQL)
      CREATE FOREIGN DATA WRAPPER search_wrapper;
      CREATE SERVER search_server FOREIGN DATA WRAPPER search_wrapper;
      CREATE FOREIGN TABLE search_foreign (id bigserial) SERVER search_server;
    SQL

    expect(sequences.pluck(:name)).to eq(%w[search_foreign_id_seq])
  end

  it 'skips identity sequences, renamed or not, and sequences of an extension' do
    connection.execute(<<~SQL)
      CREATE TABLE search_people (id bigint GENERATED ALWAYS AS IDENTITY, number bigint GENERATED ALWAYS AS IDENTITY);
      ALTER SEQUENCE search_people_id_seq RENAME TO search_renamed_seq;
      CREATE EXTENSION IF NOT EXISTS unaccent;
      CREATE SEQUENCE search_packaged_seq;
      ALTER EXTENSION unaccent ADD SEQUENCE search_packaged_seq;
    SQL

    expect(sequences).to eq([])
  end
end
