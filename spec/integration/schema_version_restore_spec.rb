# frozen_string_literal: true

require 'rails_helper'
require 'rake'
require 'tmpdir'

# db:schema:restore replaces the schema of the database the version was read from,
# so it runs against a database of its own: the task purges it.
RSpec.describe 'db:schema:restore into the database that stores the version' do
  let(:temp_dir)   { Pathname.new(Dir.mktmpdir) }
  let(:config)     { BetterStructureSql.configuration }

  before(:all) do
    # The in-memory SQLite suite database would not survive the purge and reconnect
    skip 'requires a PostgreSQL DATABASE_URL' unless ActiveRecord::Base.connection.adapter_name.match?(/postg/i)
  end

  around do |example|
    original_db_config = ActiveRecord::Base.connection_db_config
    original_rake = Rake.application
    original_config = BetterStructureSql.configuration
    restore_db_config = restore_database_config(original_db_config)
    ActiveRecord::Tasks::DatabaseTasks.purge(restore_db_config)
    ActiveRecord::Base.establish_connection(restore_db_config)
    BetterStructureSql.configuration = BetterStructureSql::Configuration.new
    load_rake_tasks
    example.run
  ensure
    Rake.application = original_rake
    BetterStructureSql.configuration = original_config
    ActiveRecord::Base.establish_connection(original_db_config)
    BetterStructureSql::SchemaVersion.reset_column_information
    connection.drop_database(restore_db_config.database)
    FileUtils.rm_rf(temp_dir)
  end

  before do
    allow(Rails).to receive(:root).and_return(temp_dir)
    stub_const('ENV', ENV.to_h.merge('CONFIRM' => '1'))
    config.enable_schema_versions = true
    DatabaseCleaner.clean # Ends its transaction: a restore reconnects, which would roll back what follows
    create_schema
  end

  # Not memoized: the restore replaces the connection pool, and a connection kept from
  # the old pool would reconnect on use and hold the database open
  delegate :connection, to: 'ActiveRecord::Base'

  def restore_database_config(db_config)
    ActiveRecord::DatabaseConfigurations::HashConfig.new(
      db_config.env_name, 'primary', db_config.configuration_hash.merge(database: "bss_restore_#{SecureRandom.hex(6)}") # the task purges it
    )
  end

  def load_rake_tasks
    Rake.application = Rake::Application.new
    Rake::Task.define_task(:environment)
    Rake::Task.define_task('db:check_protected_environments')
    load File.expand_path('../../lib/tasks/better_structure_sql.rake', __dir__)
  end

  def create_schema
    ActiveRecord::Migration.suppress_messages { CreateBetterStructureSqlSchemaVersions.migrate(:up) }
    connection.create_table(:bss_restore_posts) { |t| t.string :title, null: false }
    BetterStructureSql::SchemaVersion.reset_column_information
  end

  def dump_and_store(output_path)
    config.output_path = output_path
    BetterStructureSql::Dumper.new(config, connection).dump(store_version: false)
    BetterStructureSql::SchemaVersions.store_current(connection).version
  end

  def drift_from_stored_schema
    connection.create_table(:bss_restore_drift)
    connection.execute("INSERT INTO bss_restore_posts (title) VALUES ('lost')")
  end

  def restore(version)
    expect { Rake::Task['db:schema:restore'].invoke(version.id) }
      .to output(/Schema version #{version.id} restored/).to_stdout
  end

  shared_examples 'a schema replacement' do |output_path|
    it 'replaces the schema, data included, and records the environment' do
      version = dump_and_store(output_path)
      drift_from_stored_schema

      restore(version)

      expect(connection.tables).to include('bss_restore_posts', 'better_structure_sql_schema_versions')
      expect(connection.tables).not_to include('bss_restore_drift')
      expect(connection.index_exists?(:better_structure_sql_schema_versions, :content_hash)).to be true
      expect(connection.select_value('SELECT count(*) FROM bss_restore_posts')).to eq(0)
      expect(BetterStructureSql::SchemaVersion.count).to eq(0)
      expect(connection.select_rows('SELECT key, value FROM ar_internal_metadata ORDER BY key'))
        .to match([%w[environment test], ['schema_sha1', /\A\h{40}\z/]])
    end
  end

  context 'with a single-file version' do
    it_behaves_like 'a schema replacement', 'db/structure.sql'
  end

  context 'with a multi-file version' do
    it_behaves_like 'a schema replacement', 'db/schema'
  end

  it 'refuses a version whose content was cut off, and leaves the database alone' do
    version = dump_and_store('db/structure.sql')
    version.update_columns(content: version.content[0, 100])
    connection.execute("INSERT INTO bss_restore_posts (title) VALUES ('kept')")

    expect { BetterStructureSql::SchemaVersions.restore(version) }
      .to raise_error(BetterStructureSql::SchemaVersionError, /version #{version.id} is damaged.*The database was not changed/)
    expect(connection.select_values('SELECT title FROM bss_restore_posts')).to eq(['kept'])
    expect(BetterStructureSql::SchemaVersion.exists?(version.id)).to be true
  end

  it 'restores hand-written files of a numbered directory' do
    FileUtils.mkdir_p(temp_dir.join('db/schema/30_custom'))
    temp_dir.join('db/schema/30_custom/audit.sql').write("CREATE TABLE bss_restore_custom (id bigint);\n")

    restore(dump_and_store('db/schema'))

    expect(connection.tables).to include('bss_restore_posts', 'bss_restore_custom')
  end

  it 'restores hand-written files that do not end their last statement' do
    FileUtils.mkdir_p(temp_dir.join('db/schema/30_custom'))
    temp_dir.join('db/schema/30_custom/a.sql').write('CREATE VIEW bss_restore_one AS SELECT 1 AS n')
    temp_dir.join('db/schema/30_custom/b.sql').write("CREATE VIEW bss_restore_two AS SELECT 2 AS n\n-- the last one;")

    restore(dump_and_store('db/schema'))

    expect(connection.views).to include('bss_restore_one', 'bss_restore_two')
  end

  # Up to 0.3.1 the text was the files as they are, joined by an empty line
  describe 'a version of an earlier release' do
    def store_as_before(files)
      content = BetterStructureSql::SchemaLoader.in_load_order(files.keys).map { |name| files.fetch(name) }.join("\n\n")
      BetterStructureSql::SchemaVersions.store(
        content:, content_hash: Digest::MD5.hexdigest(content), format_type: 'sql', pg_version: '17.0', output_mode: 'multi_file',
        zip_archive: BetterStructureSql::ZipGenerator.create_from_file_map(files)
      )
    end

    it 'is restored when every file ends its last statement' do
      version = store_as_before(
        '_header.sql' => "SET client_encoding = 'UTF8';\n",
        '05_tables/a.sql' => "CREATE TABLE bss_restore_a (id bigint);\n-- the last one\n",
        '30_custom/b.sql' => "COMMENT ON TABLE bss_restore_a IS '#1; -- not the end';"
      )

      BetterStructureSql::SchemaVersions.restore(version)

      expect(connection.tables).to include('bss_restore_a')
    end

    # The text does not tell where such a file ended: archives with other files have the same one
    it 'is refused before the purge when one does not' do
      one = 'CREATE VIEW bss_restore_one AS SELECT 1 AS n'
      two = 'CREATE VIEW bss_restore_two AS SELECT 2 AS n;'
      table = "CREATE TABLE bss_restore_a (\n\n  id bigint\n);"

      [
        { '30_custom/a.sql' => one, '30_custom/b.sql' => two }, { '30_custom/a.sql' => "#{one}\n\n#{one}" },
        { '30_custom/a.sql' => "#{one}\n\n-- a comment", '30_custom/b.sql' => two }, { '30_custom/a.sql' => one, '30_custom/b.sql' => "-- a comment\n\n#{two}" },
        table.split("\n\n").each_with_index.to_h { |part, index| ["30_custom/#{index}.sql", part] }
      ].each do |files|
        expect { BetterStructureSql::SchemaVersions.restore(store_as_before(files)) }
          .to raise_error(BetterStructureSql::SchemaVersionError, /one of them has no ";" after its last statement.*The database was not changed/)
      end
      expect(connection.tables).to include('bss_restore_posts')
    end
  end

  it 'refuses a multi-file version whose archive is not its text before the purge, and says what to do with the text' do
    version = dump_and_store('db/schema')
    drift_from_stored_schema
    other_table = BetterStructureSql::ZipGenerator.create_from_file_map('05_tables/a.sql' => 'CREATE TABLE a (id bigint);')
    without_sql = BetterStructureSql::ZipGenerator.create_from_file_map('structure.txt' => 'notes')
    # A load reads numbered directories only
    not_loaded = BetterStructureSql::ZipGenerator.create_from_file_map(
      BetterStructureSql::ZipGenerator.read(version.zip_archive).transform_keys { |name| name.sub('05_tables', 'old_tables') }
    )

    {
      version.zip_archive[0, 200] => /Invalid ZIP archive/, other_table => /does not hold the files of its text/,
      without_sql => /does not hold the files of its text/, not_loaded => /does not hold the files of its text/, nil => /it has no ZIP archive/
    }.each do |zip_archive, reason|
      version.update!(zip_archive:)

      expect { BetterStructureSql::SchemaVersions.restore(version) }
        .to raise_error(BetterStructureSql::SchemaVersionError, /version #{version.id} is damaged.*The database was not changed.*save it with File\.write/) { |error|
          expect(error.message).to match(reason)
        }
      expect(connection.select_values('SELECT title FROM bss_restore_posts')).to eq(['lost'])
    end
  end

  # As on a file system that does not tell a.sql from A.sql
  it 'refuses files that overwrite each other when they are extracted, before the purge' do
    version = dump_and_store('db/schema')
    drift_from_stored_schema
    allow(BetterStructureSql::ZipGenerator).to receive(:extract_to_directory).and_wrap_original do |original, zip, directory|
      original.call(zip, directory)
      File.delete(Dir.glob("#{directory}/05_tables/*.sql").first)
    end

    expect { BetterStructureSql::SchemaVersions.restore(version) }
      .to raise_error(BetterStructureSql::SchemaVersionError, /overwrite each other on this file system.*The database was not changed/)
    expect(connection.select_values('SELECT title FROM bss_restore_posts')).to eq(['lost'])
  end

  it 'refuses to run in a transaction, which it would roll back by reconnecting' do
    version = dump_and_store('db/structure.sql')

    ActiveRecord::Base.transaction do
      connection.execute("INSERT INTO bss_restore_posts (title) VALUES ('kept')")
      expect { BetterStructureSql::SchemaVersions.restore(version) }.to raise_error(BetterStructureSql::SchemaVersionError, /roll back the open transaction/)
    end
    expect(connection.select_values('SELECT title FROM bss_restore_posts')).to eq(['kept'])
  end

  describe 'into another database' do
    let(:other_db_config) do
      application = connection_db_config
      ActiveRecord::DatabaseConfigurations::HashConfig.new(
        application.env_name, 'other', application.configuration_hash.merge(database: "#{application.database}_other")
      )
    end

    delegate :connection_db_config, to: 'ActiveRecord::Base'

    after { connection.drop_database(other_db_config.database) }

    def tables_of_other_database
      ActiveRecord::Tasks::DatabaseTasks.with_temporary_connection(other_db_config, &:tables)
    end

    it 'leaves the application connected to its own database' do
      version = dump_and_store('db/structure.sql')
      application = connection_db_config

      BetterStructureSql::SchemaVersions.restore(version, db_config: other_db_config)

      expect(connection_db_config).to eq(application)
      expect(connection.current_database).to eq(application.database)
      expect(BetterStructureSql::SchemaVersion.exists?(version.id)).to be true
      expect(tables_of_other_database).to include('bss_restore_posts')
    end

    it 'refuses a role that may drop the database but not create it again' do
      version = dump_and_store('db/structure.sql')
      role = "bss_restore_#{SecureRandom.hex(4)}"
      connection.execute("CREATE ROLE #{role} LOGIN PASSWORD 'secret'")
      connection.create_database(other_db_config.database, owner: role)
      owner = other_db_config.configuration_hash.merge(username: role, password: 'secret')
      db_config = ActiveRecord::DatabaseConfigurations::HashConfig.new('test', 'other', owner)

      expect { BetterStructureSql::SchemaVersions.restore(version, db_config:) }
        .to raise_error(BetterStructureSql::SchemaVersionError, /needs CREATEDB. The database was not changed/)
      expect(connection.select_value("SELECT count(*) FROM pg_database WHERE datname = '#{other_db_config.database}'")).to eq(1)
    ensure
      connection.drop_database(other_db_config.database)
      connection.execute("DROP ROLE IF EXISTS #{role}")
    end

    it 'does so when the load fails' do
      application = connection_db_config
      content = 'THIS IS NOT SQL;'
      version = BetterStructureSql::SchemaVersions.store(content:, content_hash: Digest::MD5.hexdigest(content), format_type: 'sql', pg_version: '17.0')

      expect { BetterStructureSql::SchemaVersions.restore(version, db_config: other_db_config) }
        .to raise_error(BetterStructureSql::SchemaLoader::LoadError)
      expect(connection.current_database).to eq(application.database)
    end

    it 'does so when the purge fails, which Rails runs from a maintenance database' do
      version = dump_and_store('db/structure.sql')
      application = connection_db_config
      role = "bss_restore_#{SecureRandom.hex(4)}"
      connection.execute("CREATE ROLE #{role} LOGIN CREATEDB PASSWORD 'secret'")
      connection.create_database(other_db_config.database)
      settings = other_db_config.configuration_hash.merge(username: role, password: 'secret')
      db_config = ActiveRecord::DatabaseConfigurations::HashConfig.new('test', 'other', settings)

      expect { BetterStructureSql::SchemaVersions.restore(version, db_config:) }
        .to raise_error(ActiveRecord::StatementInvalid, /must be owner of database/)
      expect(connection.current_database).to eq(application.database)
      expect(BetterStructureSql::SchemaVersion.exists?(version.id)).to be true
    ensure
      connection.drop_database(other_db_config.database)
      connection.execute("DROP ROLE IF EXISTS #{role}") if role
    end
  end

  it 'leaves the database purged, not half restored, when the stored schema does not load' do
    content = "CREATE TABLE bss_restore_first ();\nTHIS IS NOT SQL;\n"
    version = BetterStructureSql::SchemaVersions.store(
      content:, content_hash: Digest::MD5.hexdigest(content), format_type: 'sql', pg_version: '17.0'
    )

    expect { BetterStructureSql::SchemaVersions.restore(version) }.to raise_error(BetterStructureSql::SchemaLoader::LoadError, /THIS IS NOT SQL/)
    expect(connection.tables).to be_empty
  end
end
