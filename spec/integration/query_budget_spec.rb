# frozen_string_literal: true

require 'rails_helper'
require 'active_record/connection_adapters/sqlite3_adapter'
require_relative '../../benchmark/synthetic_schema'
require_relative '../support/query_log'

# A dump runs a fixed number of queries. One query per table (or type, index, ...) makes a
# large schema slow, most of all when the database is a network round trip away. Nor may it
# collect locks: a default PostgreSQL server has room for about 6,400 of all its sessions.
RSpec.describe 'Budget of a dump' do
  let(:temp_dir) { Dir.mktmpdir }
  let(:config) do
    BetterStructureSql::Configuration.new.tap { |c| c.output_path = File.join(temp_dir, 'structure.sql') }
  end

  before(:all) do
    next unless ActiveRecord::Base.connection.adapter_name.match?(/postg/i)

    @base_config = ActiveRecord::Base.connection_db_config.configuration_hash
    @databases = {} # only what this run has created, and therefore drops
    [5, 50].each do |size|
      database = "bss_budget_#{size}_#{SecureRandom.hex(6)}"
      ActiveRecord::Base.connection.create_database(database)
      @databases[size] = database
      connect(database) { |connection| create_schema(connection, :postgresql, size) }
    end
  end

  after(:all) do
    @databases&.each_value { |database| ActiveRecord::Base.connection.drop_database(database) }
  end

  after { FileUtils.rm_rf(temp_dir) }

  def connect(database)
    connection = ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.new(
      @base_config.merge(database:, variables: { synchronous_commit: 'off' })
    )
    yield connection
  ensure
    connection.disconnect!
  end

  def create_schema(connection, dialect, size)
    SyntheticSchema.new(dialect:, tables: size, others: size).statements.each { |sql| connection.execute(sql) }
  end

  # Queries of one dump, as statement => how often. Numbers and lists of numbers are
  # masked, so the queries of an N+1 count as one statement.
  def queries_of_dump(connection)
    QueryLog.record(connection) { BetterStructureSql::Dumper.new(config, connection).dump(store_version: false) }
            .map { |sql| sql.squish.gsub(/\d+(?:, ?\d+)*/, 'N') }.tally
  end

  def expect_same_queries(small, large)
    expect(small).not_to be_empty
    offenders = (small.keys | large.keys).reject { |sql| small[sql] == large[sql] }
    counts = offenders.map { |sql| "#{small.fetch(sql, 0)} -> #{large.fetch(sql, 0)}: #{sql.truncate(200)}" }
    expect(offenders).to be_empty, "queries that depend on the size of the schema:\n#{counts.join("\n")}"
  end

  it 'runs the same queries for 5 and 50 objects of each type on PostgreSQL' do
    skip 'requires a PostgreSQL DATABASE_URL' unless @databases

    small, large = @databases.values.map { |database| connect(database) { |connection| queries_of_dump(connection) } }
    expect_same_queries(small, large)
  end

  it 'runs the same queries for 5 and 50 objects of each type on SQLite' do
    small, large = [5, 50].map do |size|
      connection = ActiveRecord::ConnectionAdapters::SQLite3Adapter.new(adapter: 'sqlite3', database: ':memory:')
      create_schema(connection, :sqlite, size)
      queries_of_dump(connection)
    end
    expect_same_queries(small, large)
  end

  it 'has no lock on any dumped object left when it has read everything' do
    skip 'requires a PostgreSQL DATABASE_URL' unless @databases

    connect(@databases.fetch(5)) do |connection|
      adapter = BetterStructureSql::Adapters::Registry.adapter_for(connection)
      locked = adapter.with_dump_session(connection, config.search_path) do
        BetterStructureSql::SectionBuilder.new(config, connection, adapter).build
        connection.select_values(<<~SQL)
          SELECT l.relation::regclass::text FROM pg_locks l JOIN pg_class c ON c.oid = l.relation
          WHERE l.pid = pg_backend_pid() AND c.relnamespace = 'public'::regnamespace ORDER BY 1
        SQL
      end
      # Read by the migrations section with a plain query
      expect(locked - %w[schema_migrations schema_migrations_pkey]).to eq([])
    end
  end
end
