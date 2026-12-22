# frozen_string_literal: true

require 'rails_helper'

# The same database must give the same dump whatever database.yml, the role or an
# earlier statement of the session has set, and the session must not notice the dump.
RSpec.describe 'PostgreSQL dump session' do
  let(:temp_dir) { Dir.mktmpdir }
  let(:config) do
    BetterStructureSql::Configuration.new.tap { |c| c.output_path = File.join(temp_dir, 'structure.sql') }
  end
  let(:default_dump) { connect { |connection| dump(connection) } }

  before(:all) do
    skip 'requires a PostgreSQL DATABASE_URL' unless ActiveRecord::Base.connection.adapter_name.match?(/postg/i)

    @base_config = ActiveRecord::Base.connection_db_config.configuration_hash
    @databases = %w[source target].map { |role| "#{@base_config[:database]}_session_#{role}" }
    @databases.each do |database|
      ActiveRecord::Base.connection.drop_database(database)
      ActiveRecord::Base.connection.create_database(database)
    end
    connect { |connection| connection.execute(<<~SQL) }
      CREATE SCHEMA shared;
      CREATE EXTENSION citext WITH SCHEMA shared;
      CREATE TYPE mood AS ENUM ('ok', 'sad');
      CREATE FUNCTION next_mood(mood) RETURNS mood LANGUAGE sql IMMUTABLE AS $$ SELECT $1 $$;
      CREATE TABLE accounts (
        id bigserial PRIMARY KEY,
        email shared.citext NOT NULL,
        mood mood DEFAULT next_mood('ok'),
        opened_at timestamptz DEFAULT '2020-01-02 03:04:05+00',
        opened_on date DEFAULT '2020-01-02',
        trial interval DEFAULT '1 day 02:03:04',
        rate double precision DEFAULT '0.1234567890123456',
        token bytea DEFAULT '\\x00ff',
        path text DEFAULT 'a\\b',
        name text DEFAULT 'é',
        CHECK (opened_on > '1999-12-31'::date)
      );
      CREATE INDEX accounts_happy ON accounts (lower(email)) WHERE mood = 'ok';
      CREATE VIEW recent_accounts AS SELECT * FROM accounts WHERE opened_at > '2020-01-02 03:04:05+00' AND email = 'a@b.c';
    SQL
  end

  after(:all) do
    @databases&.each { |database| ActiveRecord::Base.connection.drop_database(database) }
  end

  after { FileUtils.rm_rf(temp_dir) }

  # Yields a new session, with the given database.yml settings on top of the suite's
  def connect(database = @databases.first, **settings)
    connection = ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.new(@base_config.merge(database:, **settings))
    yield connection
  ensure
    connection.disconnect!
  end

  def dump(connection)
    BetterStructureSql::Dumper.new(config, connection).dump(store_version: false)
  end

  def dump_session(connection, &)
    BetterStructureSql::Adapters::Registry.adapter_for(connection).with_dump_session(connection, config.search_path, &)
  end

  def settings(connection)
    connection.select_rows('SELECT name, setting FROM pg_settings ORDER BY name').to_h
  end

  {
    'a search_path with the schema of an extension' => { schema_search_path: '"$user", public, shared' },
    'a search_path without public' => { schema_search_path: 'shared' },
    'quote_all_identifiers' => { variables: { quote_all_identifiers: 'on' } },
    'DateStyle' => { variables: { datestyle: 'German, DMY' } },
    'IntervalStyle' => { variables: { intervalstyle: 'sql_standard' } },
    'TimeZone' => { variables: { timezone: 'Asia/Tokyo' } },
    'extra_float_digits' => { variables: { extra_float_digits: -10 } },
    'bytea_output' => { variables: { bytea_output: 'escape' } },
    'client_encoding' => { encoding: 'LATIN1' }
  }.each do |setting, options|
    it "dumps the same with #{setting}" do
      connect(**options) { |connection| expect(dump(connection)).to eq(default_dump) }
    end
  end

  it 'dumps the same with standard_conforming_strings off' do
    connect do |connection|
      skip 'PostgreSQL 19 has no other value' if connection.select_value('SHOW server_version_num').to_i >= 190_000

      connection.execute('SET standard_conforming_strings = off')
      expect(dump(connection)).to eq(default_dump)
    end
  end

  it 'dumps the same when the schema of the role or a temporary table hides a table' do
    connect do |connection|
      default_dump
      role = connection.quote_table_name(connection.select_value('SELECT current_user'))
      connection.transaction do
        connection.execute("CREATE SCHEMA #{role}; CREATE TABLE #{role}.accounts (id int); CREATE TEMPORARY TABLE recent_accounts (id int)")
        expect(dump(connection)).to eq(default_dump)
        raise ActiveRecord::Rollback
      end
    end
  end

  it 'qualifies what the search path of the dump does not reach, so the dump loads' do
    connect(schema_search_path: 'public, shared') { |connection| dump(connection) }
    connect(@databases.last) do |connection|
      connection.execute(File.read(config.output_path))
      expect(connection.select_value("SELECT format_type(atttypid, NULL) FROM pg_attribute WHERE attname = 'email' AND attrelid = 'accounts'::regclass"))
        .to eq('shared.citext')
      expect(dump(connection)).to eq(default_dump)
    end
  end

  it 'raises instead of leaving out the schema_migrations rows a policy hides from the role' do
    connect do |connection|
      connection.transaction do
        connection.execute(<<~SQL)
          CREATE TABLE schema_migrations (version varchar PRIMARY KEY);
          INSERT INTO schema_migrations VALUES ('20240101000001');
          ALTER TABLE schema_migrations ENABLE ROW LEVEL SECURITY;
          CREATE ROLE #{@databases.first}_reader;
          GRANT SELECT ON schema_migrations TO #{@databases.first}_reader;
          SET LOCAL ROLE #{@databases.first}_reader;
        SQL
        expect { dump(connection) }.to raise_error(ActiveRecord::StatementInvalid, /row-level security/)
        raise ActiveRecord::Rollback
      end
    end
  end

  it 'reads one snapshot, read-only' do
    connect do |connection|
      dump_session(connection) do
        connection.execute('SELECT 1')
        connect { |other| other.execute('CREATE TABLE created_meanwhile (id int)') }

        expect(connection.select_value("SELECT count(*) FROM pg_class WHERE relname = 'created_meanwhile'")).to eq(0)
        expect { connection.transaction(requires_new: true) { connection.execute('CREATE TABLE written (id int)') } }
          .to raise_error(ActiveRecord::StatementInvalid, /read-only transaction/)
      end
      connection.execute('DROP TABLE created_meanwhile')
    end
  end

  it 'lifts timeouts meant for web requests, which would cancel the dump of a large schema' do
    timeouts = %w[statement_timeout idle_in_transaction_session_timeout]
    connect(variables: timeouts.index_with(60_000)) do |connection|
      lifted = dump_session(connection) { timeouts.map { |name| connection.select_value("SHOW #{name}") } }
      expect(lifted).to eq(%w[0 0])
    end
  end

  describe 'afterwards' do
    let(:options) do
      { schema_search_path: 'shared, public', encoding: 'LATIN1',
        variables: { datestyle: 'German, DMY', timezone: 'Asia/Tokyo', quote_all_identifiers: 'on', statement_timeout: 60_000 } }
    end

    it 'restores the settings of the session' do
      connect(**options) do |connection|
        before = settings(connection)
        dump(connection)
        expect(settings(connection)).to eq(before)
        expect(connection.select_value("SELECT 'é'").encoding).to eq(Encoding::ISO_8859_1)
        expect(connection).not_to be_transaction_open
      end
    end

    it 'restores the settings inside a transaction that was already open, and keeps its changes' do
      connect(**options) do |connection|
        connection.transaction do
          connection.execute("CREATE TABLE public.uncommitted (id int); SET LOCAL timezone TO 'Europe/Paris'")
          before = settings(connection)
          expect(dump(connection)).to include('CREATE TABLE IF NOT EXISTS "uncommitted"')
          expect(settings(connection)).to eq(before)
          raise ActiveRecord::Rollback
        end
      end
    end

    it 'restores the settings when introspection fails, and an open transaction stays usable' do
      connect(**options) do |connection|
        [connection.method(:transaction), ->(&block) { block.call }].each do |around|
          around.call do
            connection.execute('SELECT 1')
            before = settings(connection)
            expect { dump_session(connection) { connection.execute('SELECT missing') } }.to raise_error(ActiveRecord::StatementInvalid, /missing/)
            expect { dump_session(connection) { raise IOError } }.to raise_error(IOError)
            expect(settings(connection)).to eq(before)
          end
        end
      end
    end
  end

  it 'dumps through a connection that may not write' do
    connect(replica: true, variables: { default_transaction_read_only: 'on' }) do |connection|
      expect(connection).to be_preventing_writes
      expect(dump(connection)).to eq(default_dump)
    end
  end
end
