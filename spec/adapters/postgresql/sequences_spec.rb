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
  it 'does not keep a sequence that something else uses, because all of that waits for the table' do
    connection.execute(<<~SQL)
      CREATE TABLE search_shared (id bigserial, other bigint DEFAULT nextval('search_shared_id_seq'));
      CREATE TABLE search_copy (LIKE search_shared INCLUDING ALL);
      CREATE VIEW search_view AS SELECT last_value FROM search_shared_id_seq;
      CREATE DOMAIN search_domain AS bigint DEFAULT nextval('search_shared_id_seq');
      CREATE FUNCTION search_function() RETURNS bigint LANGUAGE sql BEGIN ATOMIC SELECT nextval('search_shared_id_seq'); END;
    SQL

    expect(sequences).to eq([])
  end

  # All tables of a tree come together, the parent first and then its partitions by name
  it 'keeps the sequence that a partition has of its own, because its parent or an earlier partition can use it' do
    connection.execute(<<~SQL)
      CREATE TABLE search_parts (id bigserial, k integer) PARTITION BY LIST (k);
      CREATE TABLE search_part PARTITION OF search_parts FOR VALUES IN (1);
      CREATE TABLE search_part_own (id bigserial, k integer);
      ALTER TABLE search_parts ATTACH PARTITION search_part_own FOR VALUES IN (2);
    SQL

    expect(sequences.pluck(:name)).to eq(%w[search_part_own_id_seq])
  end

  # In a transaction that has just created everything, as after a load, the planner takes a list of hundreds for one row
  it 'does not read a catalog again for each sequence when the server has no statistics' do
    connection.execute(<<~SQL)
      DO $$ BEGIN FOR i IN 1..150 LOOP
        EXECUTE format('CREATE TABLE search_t%1$s (id bigserial, k integer, PRIMARY KEY (id, k)) PARTITION BY LIST (k)', i);
        FOR j IN 1..10 LOOP EXECUTE format('CREATE TABLE search_t%1$s_%2$s PARTITION OF search_t%1$s FOR VALUES IN (%2$s)', i, j); END LOOP;
      END LOOP; END $$;
    SQL
    adapter = BetterStructureSql::Adapters::PostgresqlAdapter.new(connection)
    catalog = connection.select_value('SELECT count(*) FROM pg_class') + connection.select_value('SELECT count(*) FROM pg_depend')

    [adapter.method(:fetch_sequences), adapter.method(:fetch_dependencies)].each do |fetch|
      queries = QueryLog.record(connection) { fetch.call(connection) }
      expect(queries.map { |query| QueryLog.rows_read(connection, query) }).to all(be < 20 * catalog)
    end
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
