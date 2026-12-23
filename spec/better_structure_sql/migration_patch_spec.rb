# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

RSpec.describe BetterStructureSql::MigrationPatch do
  let(:temp_dir)   { Pathname.new(Dir.mktmpdir) }
  let(:schema_dir) { temp_dir.join('db/schema').to_s }
  let(:config)     { BetterStructureSql.configuration }

  around do |example|
    original_config = BetterStructureSql.configuration
    original_format = ActiveRecord.schema_format
    BetterStructureSql.configuration = BetterStructureSql::Configuration.new
    ActiveRecord.schema_format = :sql
    example.run
  ensure
    BetterStructureSql.configuration = original_config
    ActiveRecord.schema_format = original_format
    FileUtils.rm_rf(temp_dir)
  end

  before do
    allow(Rails).to receive(:root).and_return(temp_dir)
    config.output_path = 'db/schema'
    FileUtils.mkdir_p(File.join(schema_dir, '05_tables'))
    File.write(File.join(schema_dir, '05_tables/000001.sql'), 'CREATE TABLE bss_patch_users (id bigint);')
  end

  # On a real database, because what goes wrong here is lost data
  describe 'maintain_test_schema!' do
    # Rails' own class methods, on a class of its own so the real one stays as Rails made it
    let(:migration)     { Class.new(ActiveRecord::Migration[7.1]).extend(described_class::MaintainTestSchemaPatch) }
    let(:database)      { temp_dir.join('app.sqlite3').to_s }
    let(:configuration) { sqlite_config(database) }
    let(:rails_env)     { 'test' }

    # A connection handler of its own: the suite's connection would not survive a purge
    around do |example|
      handler = ActiveRecord::Base.connection_handler
      configurations = ActiveRecord::Base.configurations
      ActiveRecord::Base.connection_handler = ActiveRecord::ConnectionAdapters::ConnectionHandler.new
      ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: ':memory:') # for DatabaseCleaner
      example.run
    ensure
      ActiveRecord::Base.connection_handler.clear_all_connections!(:all)
      ActiveRecord::Base.connection_handler = handler
      ActiveRecord::Base.configurations = configurations
    end

    before do
      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new(rails_env))
      tasks = Object.new.extend(ActiveRecord::Tasks::DatabaseTasks).extend(described_class::DatabaseTasksPatch)
      tasks.register_task(/sqlite/, 'ActiveRecord::Tasks::SQLiteDatabaseTasks')
      tasks.db_dir = temp_dir.join('db').to_s
      stub_const('ActiveRecord::Tasks::DatabaseTasks', tasks)

      sql(database, 'CREATE TABLE users (id integer)', 'INSERT INTO users VALUES (1)')
      connect(configuration)
    end

    def sqlite_config(path)
      ActiveRecord::DatabaseConfigurations::HashConfig.new(rails_env, 'primary', { adapter: 'sqlite3', database: path })
    end

    def connect(db_config)
      ActiveRecord::Base.configurations = [configuration]
      ActiveRecord::Base.establish_connection(db_config)
    end

    # Reads and writes past ActiveRecord, so neither its pools nor its transactions matter
    def sql(path, *statements)
      SQLite3::Database.new(path).then do |connection|
        statements.map { |statement| connection.execute(statement) }.last
      ensure
        connection.close
      end
    end

    def tables
      sql(database, "SELECT name FROM sqlite_master WHERE type = 'table'").flatten
    end

    def users
      sql(database, 'SELECT count(*) FROM users').flatten.first
    end

    # What Rails records when it migrates a database
    def recorded_environment(environment)
      sql(database,
          'CREATE TABLE schema_migrations (version varchar PRIMARY KEY)', "INSERT INTO schema_migrations VALUES ('1')",
          'CREATE TABLE ar_internal_metadata (key varchar PRIMARY KEY, value varchar, created_at datetime, updated_at datetime)',
          "INSERT INTO ar_internal_metadata VALUES ('environment', '#{environment}', '2026-01-01', '2026-01-01')")
    end

    it 'reloads a test database that does not match the schema directory, and records environment and checksum' do
      migration.maintain_test_schema!

      expect(tables).to include('bss_patch_users')
      expect(tables).not_to include('users')
      expect(sql(database, 'SELECT key, value FROM ar_internal_metadata ORDER BY key'))
        .to eq([%w[environment test], ['schema_sha1', BetterStructureSql::SchemaLoader.schema_sha1(schema_dir)]])
    end

    it 'keeps a test database that matches the schema directory' do
      migration.maintain_test_schema!
      sql(database, 'INSERT INTO bss_patch_users VALUES (1)')
      migration.maintain_test_schema!

      expect(sql(database, 'SELECT count(*) FROM bss_patch_users')).to eq([[1]])
    end

    it 'fails on pending migrations' do
      temp_dir.join('migrate').mkpath
      temp_dir.join('migrate/20260101000000_create_cats.rb').write("class CreateCats < ActiveRecord::Migration[7.1]; end\n")
      allow(ActiveRecord::Migrator).to receive(:migrations_paths).and_return([temp_dir.join('migrate').to_s])

      expect { migration.maintain_test_schema! }.to raise_error(ActiveRecord::PendingMigrationError)
    end

    %w[development production staging].each do |environment|
      context "when Rails runs in #{environment}" do
        let(:rails_env) { environment }

        it 'touches no data' do
          migration.maintain_test_schema!

          expect(users).to eq(1)
        end
      end
    end

    it 'refuses a test database that belongs to production, as db:test:prepare does' do
      recorded_environment('production')

      expect { migration.maintain_test_schema! }.to raise_error(ActiveRecord::ProtectedEnvironmentError)
      expect(users).to eq(1)
    end

    it 'refuses a test database that belongs to another environment' do
      recorded_environment('development')

      expect { migration.maintain_test_schema! }.to raise_error(ActiveRecord::EnvironmentMismatchError)
      expect(users).to eq(1)
    end

    it 'reloads the configured test database, not one the process happens to be connected to' do
      other = temp_dir.join('other.sqlite3').to_s
      sql(other, 'CREATE TABLE users (id integer)', 'INSERT INTO users VALUES (1)')
      connect(sqlite_config(other))
      migration.maintain_test_schema!

      expect(ActiveRecord::Base.connection_db_config.database).to eq(other)
      expect(sql(other, 'SELECT count(*) FROM users')).to eq([[1]])
      expect(tables).to include('bss_patch_users')
    end

    it 'keeps the connection to another database, with what is in memory and in an open transaction' do
      connect(sqlite_config(':memory:'))
      ActiveRecord::Base.connection.create_table(:kept)
      ActiveRecord::Base.transaction do
        ActiveRecord::Base.connection.execute('INSERT INTO kept DEFAULT VALUES')
        migration.maintain_test_schema!
      end

      expect(ActiveRecord::Base.connection.select_value('SELECT count(*) FROM kept')).to eq(1)
      expect(tables).to include('bss_patch_users')
    end

    it 'loads the schema into an in-memory test database, which stays connected' do
      in_memory = sqlite_config(':memory:')
      connect(in_memory)
      ActiveRecord::Base.configurations = [in_memory]
      migration.maintain_test_schema!

      expect(ActiveRecord::Base.connection.tables).to include('bss_patch_users')
    end

    it 'keeps an in-memory database when the test database is another one in memory' do
      connect(sqlite_config(':memory:'))
      ActiveRecord::Base.connection.create_table(:kept)
      ActiveRecord::Base.configurations = [configuration.class.new('test', 'primary', { adapter: 'sqlite3', database: ':memory:', timeout: 100 })]
      migration.maintain_test_schema!

      expect(ActiveRecord::Base.connection.table_exists?(:kept)).to be true
    end

    it 'erases nothing when the schema directory has no file that a load reads' do
      FileUtils.rm(File.join(schema_dir, '05_tables/000001.sql'))
      FileUtils.mkdir(File.join(schema_dir, '05_tables/a_directory.sql'))
      File.write(File.join(schema_dir, 'notes.sql'), 'SELECT 1;')

      expect { migration.maintain_test_schema! }.to raise_error(SystemExit).and output(/contains no SQL files/).to_stderr
      expect(users).to eq(1)
    end

    {
      'replace_default_load is on' => -> { config.replace_default_load = true },
      'replace_default_dump is on' => -> { config.replace_default_dump = true },
      'the schema is a single file' => -> { config.output_path = 'db/structure.sql' },
      'maintain_test_schema is off' => -> { allow(ActiveRecord).to receive(:maintain_test_schema).and_return(false) },
      'Rails has no tasks for the database' => lambda {
        ActiveRecord::Base.configurations = [configuration.class.new('test', 'primary', configuration.configuration_hash.merge(database_tasks: false))]
      }
    }.each do |situation, prepare|
      it "leaves the database to Rails when #{situation}" do
        instance_exec(&prepare)
        migration.maintain_test_schema!

        expect(users).to eq(1)
      end
    end
  end

  describe 'DatabaseTasksPatch' do
    # Stands in for ActiveRecord::Tasks::DatabaseTasks without patching the real singleton
    let(:rails_tasks) do
      Module.new do
        def structure_load(_db_config, filename, *)
          "rails loaded #{filename}"
        end

        def check_schema_file(filename)
          "rails checked #{filename}"
        end

        private

        def schema_sha1(file)
          "rails sha1 of #{file}"
        end
      end
    end
    let(:tasks) do
      Object.new.extend(ActiveRecord::Tasks::DatabaseTasks).extend(rails_tasks).extend(described_class::DatabaseTasksPatch)
    end

    after { ActiveRecord::Base.connection.drop_table(:bss_patch_users, if_exists: true) }

    it 'loads a schema directory with the schema loader' do
      tasks.structure_load(ActiveRecord::Base.connection_db_config, schema_dir)

      expect(ActiveRecord::Base.connection.table_exists?(:bss_patch_users)).to be true
    end

    it 'leaves a schema file to Rails' do
      expect(tasks.structure_load(nil, 'db/structure.sql')).to eq('rails loaded db/structure.sql')
    end

    it 'checksums every SQL file of a directory' do
      checksum = tasks.send(:schema_sha1, schema_dir)
      File.write(File.join(schema_dir, '_header.sql'), 'SET check_function_bodies = false;')

      expect(checksum).to match(/\A\h{40}\z/)
      expect(tasks.send(:schema_sha1, schema_dir)).not_to eq(checksum)
    end

    it 'leaves the checksum of a file to Rails' do
      expect(tasks.send(:schema_sha1, 'db/structure.sql')).to eq('rails sha1 of db/structure.sql')
    end

    it 'accepts a directory with SQL files as the schema file' do
      expect(tasks.check_schema_file(schema_dir)).to be_nil
    end

    it 'says how to get out of a directory without SQL files, which db:migrate would stop at' do
      empty = temp_dir.join('db/empty').tap(&:mkpath)

      expect { tasks.check_schema_file(empty) }
        .to raise_error(SystemExit).and output(%r{db/empty contains no SQL files\. If it is empty, delete it and run `bin/rails db:migrate`}).to_stderr
    end

    it 'leaves the check of a file to Rails' do
      expect(tasks.check_schema_file('db/structure.sql')).to eq('rails checked db/structure.sql')
    end
  end
end
