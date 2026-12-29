# frozen_string_literal: true

require 'rails_helper'
require 'rake'
require 'tmpdir'

# db:schema:restore replaces the schema of the database the version was read from,
# so it runs against a database of its own: the task purges it.
RSpec.describe 'db:schema:restore into the database that stores the version' do
  let(:temp_dir)   { Pathname.new(Dir.mktmpdir) }
  let(:kept_dir)   { Dir.mktmpdir }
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
    FileUtils.rm_rf([temp_dir, kept_dir])
  end

  before do
    allow(Rails).to receive(:root).and_return(temp_dir)
    stub_const('ENV', ENV.to_h.merge('CONFIRM' => '1', 'TMPDIR' => kept_dir)) # Where a restore that fails leaves the version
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

  # As an earlier release stored it, which did not ask whether it can be loaded
  def store_unchecked(content, **attributes)
    BetterStructureSql::SchemaVersions.store(content:, content_hash: Digest::MD5.hexdigest(content), format_type: 'sql', pg_version: '17.0', **attributes)
  end

  def expect_refusal(version, reason)
    connection.execute("TRUNCATE bss_restore_posts; INSERT INTO bss_restore_posts (title) VALUES ('kept')")

    expect { BetterStructureSql::SchemaVersions.restore(version) }
      .to raise_error(BetterStructureSql::SchemaVersionError, /version #{version.id} cannot be restored: #{reason}.*The database was not changed/m)
    expect(connection.select_values('SELECT title FROM bss_restore_posts')).to eq(['kept'])
    expect(BetterStructureSql::SchemaVersion.exists?(version.id)).to be true
    expect(temporary_databases).to eq([])
  end

  def with_settings(db_config, **settings)
    ActiveRecord::DatabaseConfigurations::HashConfig.new(db_config.env_name, db_config.name, db_config.configuration_hash.merge(settings))
  end

  def temporary_databases
    connection.select_values("SELECT datname FROM pg_database WHERE datname LIKE 'bss_restore_%\\_restore\\_%' ORDER BY 1").grep(/\A#{connection.current_database[0, 38]}_restore_/)
  end

  it 'refuses a version whose content was cut off, and leaves the database alone' do
    version = dump_and_store('db/structure.sql')
    version.update_columns(content: version.content[0, 100])

    expect_refusal(version, 'its content does not match its hash')
  end

  describe 'a version that does not load, for a reason that can be known before the purge' do
    {
      'is cut off in a string' => ["CREATE TABLE a (x text);\nCREATE TABLE b (x text DEFAULT 'abc", /schema\.sql:2: .*ends within a string/],
      'is cut off in a comment' => ["CREATE TABLE a (x text);\n/* A dump into", /schema\.sql:\d+: .*ends within a comment/],
      'has the rows of a COPY' => ["CREATE TABLE a (x text);\nCOPY a (x) FROM stdin;\none\n\\.\n", /schema\.sql:2: COPY/],
      'has comments only' => ["-- Tables\n", /it has no statement/],
      'was stored in the middle of a merge' => ["CREATE TABLE a (x text);\n<<<<<<< HEAD\nCREATE TABLE a (x text);\n=======\n>>>>>>> main\n", /it has the markers of a merge conflict/],
      'is a dump of SQLite' => ["-- a comment\n\nPRAGMA foreign_keys = ON;\nCREATE TABLE a (x text);\n", /it is a dump of another database.*PRAGMA foreign_keys = ON;/],
      'is a dump of MySQL' => ["set foreign_key_checks = 0;\n\nCREATE TABLE a (x text);\n", /it is a dump of another database.*set foreign_key_checks = 0;/],
      'is a dump of MySQL without settings' => ['CREATE TABLE `a` (`id` bigint);', /it is a dump of another database.*CREATE TABLE `a`/],
      'needs an extension that the server does not have' => ["CREATE EXTENSION IF NOT EXISTS pgcrypto;\nCREATE EXTENSION \"bss-nowhere\";\nCREATE TABLE a (x text);\n", /schema\.sql:2: .*extension.*bss-nowhere/],
      'needs a version of an extension that there is not' => ["CREATE EXTENSION pgcrypto VERSION '0.1';\n", /schema\.sql:1: .*extension "pgcrypto" has no installation script .*0\.1/],
      'needs a role that does not exist' => ["CREATE TABLE a (x text);\n\nCREATE POLICY p ON a TO bss_nobody;\n", /schema\.sql:3: .*role "bss_nobody" does not exist.*CREATE POLICY p ON a/m],
      'is not SQL' => ["CREATE TABLE a (x text);\nTHIS IS NOT SQL;\n", /schema\.sql:2: .*syntax error.*THIS IS NOT SQL/m]
    }.each do |description, (content, reason)|
      it "is refused when it #{description}" do
        expect_refusal(store_unchecked(content), reason)
      end
    end

    it 'is refused when it drops tables and is broken at the end, and no row is lost' do
      ['bss_restore_posts', 'public.bss_restore_posts'].each do |table|
        expect_refusal(store_unchecked("DROP TABLE IF EXISTS #{table};\nCREATE TABLE #{table} (title text);\nCREATE TABEL b (x text);\n"), /schema\.sql:3: .*TABEL/m)
      end
      # A session of PostgreSQL has one database
      expect_refusal(store_unchecked("DROP TABLE IF EXISTS postgres.public.bss_restore_posts;\n"), /schema\.sql:1: .*cross-database references are not implemented/m)
    end

    it 'is refused when it is Ruby that does not parse' do
      expect_refusal(store_unchecked("ActiveRecord::Schema.define do\n  create_table 'a' do |t|\n", format_type: 'rb'), /schema\.rb:\d+: .*syntax error/m)
    end

    {
      'is for a Rails version that does not exist' => ["ActiveRecord::Schema[9.9].define do\nend\n", /schema\.rb:1: .*Unknown migration version/],
      'raises something' => ["ActiveRecord::Schema.define do\n  create_table 'a'\nend\nraise 'no'\n", /schema\.rb:4: no\./],
      'ends the process' => ["ActiveRecord::Schema.define do\n  create_table 'a'\nend\nexit 3\n", /schema\.rb:4: exit\./]
    }.each do |description, (content, reason)|
      it "is refused when it is Ruby that #{description}" do
        expect_refusal(store_unchecked(content, format_type: 'rb'), reason)
      end
    end

    it 'is refused when the role may not create its extension, although it owns the database' do
      role = "bss_restore_#{SecureRandom.hex(4)}"
      connection.execute("CREATE ROLE #{role} LOGIN CREATEDB PASSWORD 'secret'")
      settings = ActiveRecord::Base.connection_db_config.configuration_hash.merge(database: "#{connection.current_database}_own", username: role, password: 'secret')
      connection.create_database(settings[:database], owner: role)
      db_config = ActiveRecord::DatabaseConfigurations::HashConfig.new('test', 'own', settings)

      expect { BetterStructureSql::SchemaVersions.restore(store_unchecked("CREATE EXTENSION dblink;\n"), db_config:) }
        .to raise_error(BetterStructureSql::SchemaVersionError, /schema\.sql:1: .*permission denied to create extension "dblink".*The database was not changed/m)
      expect(connection.select_values("SELECT datname FROM pg_database WHERE datname LIKE '#{connection.current_database}\\_own%'")).to eq([settings[:database]])
    ensure
      connection.drop_database(settings[:database])
      connection.execute("DROP ROLE #{role}")
    end

    it 'is refused when it is a directory whose dump was interrupted' do
      files = { '_header.sql' => BetterStructureSql::FileWriter.const_get(:UNFINISHED_HEADER, false), '05_tables/a.sql' => 'CREATE TABLE a (x text);' }
      version = store_unchecked(
        BetterStructureSql::SchemaLoader.join(files), output_mode: 'multi_file', zip_archive: BetterStructureSql::ZipGenerator.create_from_file_map(files)
      )

      expect_refusal(version, /_header\.sql:1: .*ends within a comment/)
    end
  end

  it 'takes no extension for missing that a function only mentions' do
    content = <<~SQL
      CREATE FUNCTION bss_restore_hint() RETURNS text LANGUAGE sql AS $$
      SELECT '
      CREATE EXTENSION bss_nowhere;'
      $$;
    SQL

    BetterStructureSql::SchemaVersions.restore(store_unchecked(content))

    expect(connection.select_value('SELECT bss_restore_hint()')).to include('CREATE EXTENSION bss_nowhere')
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
      store_unchecked(content, output_mode: 'multi_file', zip_archive: BetterStructureSql::ZipGenerator.create_from_file_map(files))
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
        .to raise_error(BetterStructureSql::SchemaVersionError, /version #{version.id} cannot be restored.*The database was not changed.*save .* with File\.write/) { |error|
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

    def database_exists?(db_config)
      connection.select_value("SELECT count(*) FROM pg_database WHERE datname = #{connection.quote(db_config.database)}") == 1
    end

    def configuration_of(url, **settings)
      resolver = ActiveRecord::DatabaseConfigurations::ConnectionUrlResolver.new(url)
      ActiveRecord::DatabaseConfigurations::HashConfig.new('test', 'other', resolver.to_hash.merge(settings))
    end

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
        .to raise_error(BetterStructureSql::SchemaVersionError, /permission denied to create database.*The database was not changed/m)
      expect(database_exists?(other_db_config)).to be true
    ensure
      connection.drop_database(other_db_config.database)
      connection.execute("DROP ROLE IF EXISTS #{role}")
    end

    # PostgreSQL could drop the database, and would refuse to create it again
    it 'refuses settings that the server does not create a database with' do
      version = dump_and_store('db/structure.sql')
      connection.create_database(other_db_config.database)
      db_config = with_settings(other_db_config, encoding: 'latin1')

      expect { BetterStructureSql::SchemaVersions.restore(version, db_config:) }
        .to raise_error(BetterStructureSql::SchemaVersionError, /creates it again.*encoding.*The database was not changed/m)
      expect(database_exists?(other_db_config)).to be true
    end

    it 'refuses a template that somebody uses: the server would drop the database and then not create it' do
      version = dump_and_store('db/structure.sql')
      connection.create_database(other_db_config.database)
      template = with_settings(other_db_config, database: "#{other_db_config.database}_template")
      connection.create_database(template.database)
      settings = template.configuration_hash
      # Nobody may use a template while it is copied
      session = PG.connect(host: settings[:host], port: settings[:port], user: settings[:username], password: settings[:password], dbname: template.database)

      expect { BetterStructureSql::SchemaVersions.restore(version, db_config: with_settings(other_db_config, template: template.database)) }
        .to raise_error(BetterStructureSql::SchemaVersionError, /creates it again, which the server refuses: .*accessed by other users.*The database was not changed/m)
      expect(database_exists?(other_db_config)).to be true
    ensure
      session&.close
      connection.drop_database(template.database)
    end

    context 'when it is of another kind' do
      delegate :with_temporary_connection, to: 'ActiveRecord::Tasks::DatabaseTasks'

      it 'refuses a dump of PostgreSQL for SQLite, which stays as it is' do
        lite = configuration_of("sqlite3:#{temp_dir}/other.sqlite3")
        with_temporary_connection(lite) { |other| other.create_table(:kept) }

        expect { BetterStructureSql::SchemaVersions.restore(dump_and_store('db/structure.sql'), db_config: lite) }
          .to raise_error(BetterStructureSql::SchemaVersionError, /dump of another database, which begins with SET client_encoding.*was not changed/)
        expect(with_temporary_connection(lite, &:tables)).to eq(['kept'])

        expect { BetterStructureSql::SchemaVersions.restore(store_unchecked("PRAGMA foreign_keys = ON;\nCREATE TABLE a (id integer);\nCREATE TABLE a (id integer);"), db_config: lite) }
          .to raise_error(BetterStructureSql::SchemaVersionError, /schema\.sql:3: .*table a already exists.*was not changed/m)
        expect(with_temporary_connection(lite, &:tables)).to eq(['kept'])

        BetterStructureSql::SchemaVersions.restore(store_unchecked("PRAGMA foreign_keys = ON;\nCREATE TABLE a (id integer);"), db_config: lite)
        expect(with_temporary_connection(lite, &:tables)).to match_array(%w[a ar_internal_metadata])
      end

      it 'loses no row of SQLite when it refuses a version that drops tables and is broken at the end' do
        lite = configuration_of("sqlite3:#{temp_dir}/other.sqlite3")
        with_temporary_connection(lite) { |other| ['CREATE TABLE people (id integer)', 'INSERT INTO people VALUES (1)'].each { |sql| other.execute(sql) } }

        %w[people main.people].each do |table|
          version = store_unchecked("DROP TABLE IF EXISTS #{table};\nCREATE TABLE #{table} (id integer);\nCREATE TABEL b (id integer);\n")
          expect { BetterStructureSql::SchemaVersions.restore(version, db_config: lite) }.to raise_error(BetterStructureSql::SchemaVersionError, /schema\.sql:3: .*TABEL.*was not changed/m)
          expect(with_temporary_connection(lite) { |other| other.select_values('SELECT id FROM people') }).to eq([1])
        end
      end

      it 'does not try out for SQLite what writes to another file' do
        lite, side = %w[other side].map { |name| configuration_of("sqlite3:#{temp_dir}/#{name}.sqlite3") }
        with_temporary_connection(side) { |other| other.create_table(:people) }

        {
          "ATTACH DATABASE '#{side.database}' AS side;\nDROP TABLE side.people;\n" => 'ATTACH',
          "VACUUM INTO '#{temp_dir}/copy.sqlite3';\n" => 'VACUUM INTO'
        }.each do |statements, name|
          version = store_unchecked("#{statements}CREATE TABLE a (id integer);\n")
          expect { BetterStructureSql::SchemaVersions.restore(version, db_config: lite) }
            .to output(/\ASchema version #{version.id} could not be tried out in a temporary database first: .*#{name}.*\n\z/).to_stderr
          expect(with_temporary_connection(lite, &:tables)).to match_array(%w[a ar_internal_metadata])
        end
        expect(with_temporary_connection(side, &:tables)).to eq([])
      end

      it 'refuses a database of SQLite that is given as a URI: Rails does not find its file, and the old tables would stay' do
        lite = configuration_of("sqlite3:#{temp_dir}/other.sqlite3")
        with_temporary_connection(lite) { |other| other.create_table(:kept) }

        expect { BetterStructureSql::SchemaVersions.restore(store_unchecked('CREATE TABLE a (id integer);'), db_config: with_settings(lite, database: "file:#{lite.database}?cache=private")) }
          .to raise_error(BetterStructureSql::SchemaVersionError, /URI.*The database was not changed/)
        expect(with_temporary_connection(lite, &:tables)).to eq(['kept'])
      end

      # A trial would have to connect to another database, and with the last connection the data is gone
      it 'leaves a database in memory as it is when it refuses a version' do
        postgresql = connection_db_config
        ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: ':memory:')
        create_schema
        version = store_unchecked("CREATE TABLE a (x text DEFAULT 'abc")

        expect { BetterStructureSql::SchemaVersions.restore(version) }.to raise_error(BetterStructureSql::SchemaVersionError, /ends within a string.*was not changed/m)
        expect(connection.tables).to include('bss_restore_posts')
        expect { BetterStructureSql::SchemaVersions.restore(store_unchecked("CREATE TABLE a (x text);\nCREATE TABEL b (x text);\n")) }
          .to raise_error(BetterStructureSql::SchemaLoader::LoadError, /TABEL.*was dropped before that/m)
      ensure
        ActiveRecord::Base.establish_connection(postgresql)
        BetterStructureSql::SchemaVersion.reset_column_information
      end

      it 'refuses an account of MySQL that may drop the database but not create it again' do
        skip 'needs a MySQL server (BSS_MYSQL_URL)' if ENV['BSS_MYSQL_URL'].blank?
        name = "bss_restore_#{SecureRandom.hex(4)}"
        server = configuration_of(ENV.fetch('BSS_MYSQL_URL'))
        mysql = configuration_of(ENV.fetch('BSS_MYSQL_URL'), database: name)
        with_temporary_connection(server) do |root|
          root.create_database(name)
          root.execute("CREATE TABLE #{name}.kept (id int)")
          root.execute("CREATE USER #{name} IDENTIFIED BY 'secret'")
          root.execute("GRANT ALL ON #{name}.* TO #{name}")
          root.execute("REVOKE CREATE ON #{name}.* FROM #{name}")
        end
        version = store_unchecked("SET foreign_key_checks = 0;\nCREATE TABLE `a` (`id` int);")

        account = configuration_of(ENV.fetch('BSS_MYSQL_URL'), database: name, username: name, password: 'secret')
        expect { BetterStructureSql::SchemaVersions.restore(version, db_config: account) }
          .to raise_error(BetterStructureSql::SchemaVersionError, /creates it again, which the server refuses: .*Access denied.*was not changed/)
        expect(with_temporary_connection(mysql, &:tables)).to eq(['kept'])

        BetterStructureSql::SchemaVersions.restore(version, db_config: mysql)
        expect(with_temporary_connection(mysql, &:tables)).to match_array(%w[a ar_internal_metadata])
      ensure
        with_temporary_connection(server) { |root| %w[DATABASE USER].each { |kind| root.execute("DROP #{kind} IF EXISTS #{name}") } } if server
      end
    end

    # A database is only the default of a session of MySQL: a version can name the real one, and its events run at once
    describe 'of MySQL, where a trial would not stay in its database' do
      let(:name)   { "bss_restore_#{SecureRandom.hex(4)}" }
      let(:server) { configuration_of(ENV.fetch('BSS_MYSQL_URL')) }
      let(:mysql)  { configuration_of(ENV.fetch('BSS_MYSQL_URL'), database: name) }

      delegate :with_temporary_connection, to: 'ActiveRecord::Tasks::DatabaseTasks'

      before do
        skip 'needs a MySQL server (BSS_MYSQL_URL)' if ENV['BSS_MYSQL_URL'].blank?
        with_temporary_connection(server) { |root| root.create_database(name) }
        with_temporary_connection(mysql) { |other| ['CREATE TABLE people (id int)', 'INSERT INTO people VALUES (1)'].each { |sql| other.execute(sql) } }
      end

      after { with_temporary_connection(server) { |root| root.drop_database(name) } if ENV['BSS_MYSQL_URL'].present? }

      def databases_created_during
        created = []
        subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') { |event| created << event.payload[:sql][/\ACREATE DATABASE `([^`]+)`/, 1] }
        yield
        created.compact.uniq
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      {
        'of mysqldump --databases' => "CREATE DATABASE IF NOT EXISTS `%<name>s`;\nUSE `%<name>s`;\nDROP TABLE IF EXISTS `people`;\nCREATE TABLE `people` (`id` int);\n",
        'that names its database' => "DROP TABLE IF EXISTS `%<name>s`.`people`;\nCREATE TABLE `%<name>s`.`people` (`id` int);\n",
        'with an event' => "CREATE TABLE `people` (`id` int);\nCREATE EVENT `nightly` ON SCHEDULE EVERY 1 DAY DO DELETE FROM `%<name>s`.`people`;\n"
      }.each do |description, sql|
        it "keeps every row when a version #{description} is refused, and loads nothing before the purge" do
          content = format(sql, name:)
          cut_off = store_unchecked("#{content}CREATE TABLE `b` (`x` varchar(9) DEFAULT 'abc")
          broken = store_unchecked("#{content}CREATE TABEL `b` (`x` int);\n")

          created = databases_created_during do
            expect { BetterStructureSql::SchemaVersions.restore(cut_off, db_config: mysql) }.to raise_error(BetterStructureSql::SchemaVersionError, /ends within a string.*was not changed/m)
            expect(with_temporary_connection(mysql) { |other| other.select_values('SELECT id FROM people') }).to eq([1])

            # What only the server finds, it finds after the purge. The message has to say so
            expect { expect { BetterStructureSql::SchemaVersions.restore(broken, db_config: mysql) }.not_to output.to_stderr }
              .to raise_error(BetterStructureSql::SchemaLoader::LoadError, /TABEL.*Database #{name} was dropped before that.*kept in #{kept_dir}/m)
          end
          expect(created).to eq([name])
        end
      end

      it 'keeps the version when the client stops waiting for the purge, which the server ends later' do
        waiting = Class.new(ActiveRecord::Base) { self.abstract_class = true }
        stub_const('WaitingRecord', waiting)
        waiting.establish_connection(mysql)
        waiting.connection.execute('START TRANSACTION')
        waiting.connection.select_values('SELECT id FROM people') # A DROP DATABASE has to wait for this one
        version = store_unchecked("CREATE TABLE `a` (`id` int);\n")

        expect { BetterStructureSql::SchemaVersions.restore(version, db_config: with_settings(mysql, read_timeout: 1)) }.to raise_error(ActiveRecord::ActiveRecordError) { |error|
          expect(error.message).to match(/time.*Database #{name} may still be there\. After a timeout or a lost connection a server can drop it later/mi)
          expect(File.read(error.message[/kept in (\S+):/, 1])).to eq(version.content)
        }
      ensure
        waiting&.remove_connection
      end

      it 'restores a version that names its database' do
        BetterStructureSql::SchemaVersions.restore(store_unchecked("CREATE TABLE `old` (`id` int);\nCREATE VIEW `v` AS SELECT `id` FROM `#{name}`.`old`;\n"), db_config: mysql)

        expect(with_temporary_connection(mysql, &:data_sources)).to match_array(%w[old v ar_internal_metadata])
      end
    end

    it 'goes on in the same way when the server wants another password for a second database' do
      # As with a rule in pg_hba.conf for this database, and another one for the others
      allow(ActiveRecord::Base).to receive(:establish_connection).and_wrap_original do |original, *arguments|
        temporary = arguments.first.respond_to?(:database) && arguments.first.database.to_s.match?(/_restore_\h{16}\z/)
        original.call(*(temporary ? [with_settings(arguments.first, username: 'bss_nobody')] : arguments))
      end
      version = store_unchecked("CREATE TABLE a (x text);\n")

      expect { BetterStructureSql::SchemaVersions.restore(version, db_config: other_db_config) }
        .to output(/\ASchema version #{version.id} could not be tried out in a temporary database first: .*bss_nobody.*\n\z/).to_stderr
      expect(tables_of_other_database).to include('a')
      expect(connection.select_values("SELECT datname FROM pg_database WHERE datname LIKE '#{other_db_config.database[0, 38]}\\_restore\\_%'")).to eq([])
    end

    it 'stops when it cannot connect to the second database for another reason, which may be over when it comes to the purge' do
      connection.create_database(other_db_config.database)
      allow(ActiveRecord::Base).to receive(:establish_connection).and_wrap_original do |original, *arguments|
        temporary = arguments.first.respond_to?(:database) && arguments.first.database.to_s.match?(/_restore_\h{16}\z/)
        original.call(*(temporary ? [with_settings(arguments.first, port: 1)] : arguments))
      end
      version = store_unchecked("CREATE TABLE a (x text);\n")
      allow(ActiveRecord::Tasks::DatabaseTasks).to receive(:purge)

      expect { BetterStructureSql::SchemaVersions.restore(version, db_config: other_db_config) }
        .to raise_error(BetterStructureSql::SchemaVersionError, /\ASchema version #{version.id} could not be tried out.*refused.*The database was not changed\z/m)
      expect(ActiveRecord::Tasks::DatabaseTasks).not_to have_received(:purge)
    end

    it 'takes a number for the name of a database, as in database.yml without quotes' do
      number = SecureRandom.random_number(10**12)
      db_config = with_settings(other_db_config, database: number)

      BetterStructureSql::SchemaVersions.restore(store_unchecked("CREATE TABLE a (x text);\n"), db_config:)

      expect(ActiveRecord::Tasks::DatabaseTasks.with_temporary_connection(db_config, &:tables)).to include('a')
    ensure
      connection.drop_database(number)
    end

    it 'does so when the version does not load' do
      application = connection_db_config

      expect { BetterStructureSql::SchemaVersions.restore(store_unchecked('THIS IS NOT SQL;'), db_config: other_db_config) }
        .to raise_error(BetterStructureSql::SchemaVersionError, /THIS IS NOT SQL/)
      expect(connection.current_database).to eq(application.database)
    end

    it 'goes on when the server does not let it connect to a second database, and says before the purge that the version was not tried out' do
      connection.create_database(other_db_config.database)
      # As behind a pg_hba.conf or a pooler that lists the databases: it can be created, and not be reached
      settings = other_db_config.configuration_hash
      subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |event|
        name = event.payload[:sql][/\ACREATE DATABASE "(\w+_restore_\h{16})"/, 1]
        next unless name

        session = PG.connect(host: settings[:host], port: settings[:port], user: settings[:username], password: settings[:password], dbname: 'postgres')
        session.exec("DROP DATABASE #{name}")
        session.close
      end
      version = store_unchecked("CREATE TABLE a (x text);\n")

      expect { BetterStructureSql::SchemaVersions.restore(version, db_config: other_db_config) }
        .to output(/\ASchema version #{version.id} could not be tried out in a temporary database first: .*#{other_db_config.database[0, 38]}_restore_\h{16}.*\n\z/).to_stderr
      expect(tables_of_other_database).to include('a')

      expect { BetterStructureSql::SchemaVersions.restore(store_unchecked('THIS IS NOT SQL;'), db_config: other_db_config) }
        .to raise_error(BetterStructureSql::SchemaLoader::LoadError, /THIS IS NOT SQL.*was dropped before that/m) { |error| expect(error.message).not_to include('temporary database') }
        .and output(/could not be tried out/).to_stderr
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    # Also when the database is there after the error: a server can go on with a DROP DATABASE whose client is gone
    it 'does so when the purge fails, which Rails runs from a maintenance database, and keeps the version in a file' do
      version = dump_and_store('db/structure.sql')
      application = connection_db_config
      template = connection.quote_table_name(other_db_config.database)
      connection.create_database(other_db_config.database)
      # Not a session in it: Rails edge drops a database that others use (WITH FORCE)
      connection.execute("ALTER DATABASE #{template} IS_TEMPLATE true")

      expect { BetterStructureSql::SchemaVersions.restore(version, db_config: other_db_config) }
        .to raise_error(ActiveRecord::StatementInvalid) { |error|
          expect(error.message).to match(/cannot drop a template database.*Database #{other_db_config.database} may still be there.*If it is gone or empty, load the schema/m)
          expect(File.read(error.message[/kept in (\S+):/, 1])).to eq(version.content)
        }
      expect(connection.current_database).to eq(application.database)
      expect(BetterStructureSql::SchemaVersion.exists?(version.id)).to be true
    ensure
      connection.execute("ALTER DATABASE #{template} IS_TEMPLATE false")
    end
  end

  # A session cannot leave its database on PostgreSQL, but these reach the server or the real database from any of them.
  # A second time some of them fail: the version was restored by 0.4.0, and lost with a trial
  describe 'a version with a statement that is not only about its own database' do
    let(:role) { "bss_restore_#{SecureRandom.hex(4)}" }

    after { connection.execute("DROP ROLE IF EXISTS #{role}") }

    {
      'CREATE ROLE' => 'CREATE ROLE %<role>s;', 'create user' => 'create user %<role>s;', 'CREATE GROUP' => 'DO $$ BEGIN CREATE GROUP %<role>s; END $$;',
      'ALTER DATABASE' => "CREATE FUNCTION f() RETURNS void LANGUAGE plpgsql AS $$ BEGIN EXECUTE 'ALTER DATABASE %<name>s CONNECTION LIMIT 9'; END $$;\nSELECT f();",
      'ON DATABASE' => "COMMENT ON DATABASE %<name>s IS 'x';", 'DROP OWNED' => "CREATE ROLE %<role>s;\nDROP OWNED BY %<role>s;",
      # True in the real database only
      'current_database' => "DO $$ BEGIN IF current_database() <> '%<name>s' THEN RAISE EXCEPTION 'wrong database'; END IF; END $$;",
      '%<name>s.public.a' => 'CREATE INDEX i ON %<name>s.public.a (x);', '%<name>s.public.s' => "CREATE SEQUENCE s;\nCREATE TABLE b (x bigint DEFAULT nextval('%<name>s.public.s'));",
      '"%<name>s"."public"."a"' => 'CREATE VIEW v AS SELECT * FROM "%<name>s"."public"."a";',
      # These connect to another database, which can be the real one
      'dblink_exec' => "CREATE EXTENSION dblink;\nSELECT dblink_exec('dbname=%<name>s', 'DELETE FROM a') WHERE false;",
      'CREATE SERVER' => "CREATE EXTENSION postgres_fdw;\nCREATE SERVER s FOREIGN DATA WRAPPER postgres_fdw OPTIONS (dbname '%<name>s');",
      # The settings of the server name the only database that can have this extension, and not every server offers it
      'pg_cron' => "DO $$ BEGIN PERFORM 'CREATE EXTENSION pg_cron'; END $$;"
    }.each do |name, sql|
      it "is restored without a trial, and says so before the purge: #{name}" do
        version = store_unchecked("CREATE TABLE a (x text);\n#{format(sql, role:, name: connection.current_database)}\n")
        created = []
        subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') { |event| created << event.payload[:sql][/\ACREATE DATABASE.*_restore_\h{16}/] }

        expect { BetterStructureSql::SchemaVersions.restore(version) }
          .to output(/\ASchema version #{version.id} could not be tried out in a temporary database first: it has #{Regexp.escape(name == 'DROP OWNED' ? 'CREATE ROLE' : format(name, name: connection.current_database))},.*\n\z/).to_stderr
        expect(connection.tables).to include('a')
        expect(created.compact).to eq([])
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end
    end

    it 'is tried out when it only looks like that' do
      version = store_unchecked(<<~SQL)
        CREATE EXTENSION dblink;
        CREATE TABLE a (id bigserial, "database" text, "user" text);
        CREATE SEQUENCE b OWNED BY a.id;
        CREATE VIEW v AS SELECT a.id FROM a JOIN a "role" ON "role".id = a.id;
        CREATE TABLE #{connection.current_database} (x text); -- As with a table "shop" in the database "shop"
        CREATE VIEW w AS SELECT #{connection.current_database}.x FROM public.#{connection.current_database};
      SQL

      expect { BetterStructureSql::SchemaVersions.restore(version) }.not_to output.to_stderr
      expect(connection.tables).to include('a')
    end
  end

  it 'is one load for those who count them' do
    loads = []
    subscriber = ActiveSupport::Notifications.subscribe('load.better_structure_sql') { |event| loads << event.payload[:statement_count] }

    BetterStructureSql::SchemaVersions.restore(store_unchecked("CREATE TABLE a (x text);\nCREATE TABLE b (x text);\n"))

    expect(loads).to eq([2])
    expect(temporary_databases).to eq([])
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  describe 'a load that fails after all, when the database is gone' do
    around do |example|
      configurations = ActiveRecord::Base.configurations
      settings = ActiveRecord::Base.connection_db_config.configuration_hash
      ActiveRecord::Base.configurations = { 'production' => settings.stringify_keys }
      example.run
    ensure
      ActiveRecord::Base.configurations = configurations
    end

    let(:db_config) { ActiveRecord::DatabaseConfigurations::HashConfig.new('production', 'primary', ActiveRecord::Base.connection_db_config.configuration_hash) }
    let(:role)      { "bss_restore_#{SecureRandom.hex(4)}" }

    it 'keeps the version in a file and says where' do
      version = store_unchecked("CREATE TABLE bss_restore_first ();\nCREATE ROLE #{role};\nTHIS IS NOT SQL;\n")
      kept = nil

      expect do
        expect { BetterStructureSql::SchemaVersions.restore(version, db_config:) }.to raise_error(BetterStructureSql::SchemaLoader::LoadError) { |error|
          expect(error.message).to match(/THIS IS NOT SQL.*Database #{connection.current_database} was dropped before that, with everything in it\. To load.*rails db:drop db:create db:schema:load\./m)
          expect(error.message).not_to include('temporary database')
          kept = error.message[/kept in (\S+):/, 1]
          expect(error.message).to start_with("#{kept}:3: ")
        }
      end.to output(/could not be tried out/).to_stderr
      expect(connection.tables).to be_empty

      File.write(kept, File.read(kept).sub(/^CREATE ROLE.*/m, 'CREATE TABLE bss_restore_second ();'))
      BetterStructureSql::SchemaLoader.new.load_and_record(kept)
      expect(connection.tables).to include('bss_restore_first', 'bss_restore_second')
    ensure
      connection.execute("DROP ROLE IF EXISTS #{role}")
    end

    it 'has the place of the file in the log when the terminal is gone' do
      version = store_unchecked("CREATE TABLE a (x text);\nALTER ROLE #{connection.quote_column_name(connection.select_value('SELECT current_user'))} RESET bss.nothing;\n")
      log = StringIO.new
      allow(Rails).to receive(:logger).and_return(ActiveSupport::Logger.new(log))
      allow($stderr).to receive(:puts).and_raise(Errno::EPIPE)

      expect { BetterStructureSql::SchemaVersions.restore(version, db_config:) }.to raise_error(Errno::EPIPE)
      expect(log.string).to match(/version #{version.id} could not be tried out/)
    end

    # What Ctrl-C and SIGTERM raise, and exit. None of them is an error
    { 'Ctrl-C' => ['raise Interrupt', Interrupt], 'SIGTERM' => ["raise SignalException, 'TERM'", SignalException], 'an exit' => ['exit 3', SystemExit], 'a throw' => ['throw :bss_stop', nil] }.each do |description, (ruby, error)|
      it "keeps the version and says where when #{description} stops it" do
        loads = temp_dir.join('loads')
        content = "ActiveRecord::Schema.define { create_table 'a' }\nFile.write('#{loads}', '.', mode: 'a')\n#{ruby} if File.size('#{loads}') == 2\n"
        version = store_unchecked(content, format_type: 'rb')
        restore = -> { catch(:bss_stop) { BetterStructureSql::SchemaVersions.restore(version, db_config:) } }
        output = StringIO.new
        allow($stderr).to receive(:puts) { |line| output.puts(line) }

        error ? expect(&restore).to(raise_error(error)) : restore.call

        expect(output.string).to match(/\ADatabase #{connection.current_database} was dropped before that.*kept in \S+schema\.rb:/)
        expect(File.read(output.string[/kept in (\S+):/, 1])).to eq(content)
        expect(temporary_databases).to eq([])
      end
    end

    # The server goes on with such a statement when its client is gone
    [%w[created TERM], %w[created HUP], %w[dropped HUP], %w[dropped QUIT], %w[dropped INT]].each do |description, signal_name|
      it "leaves no temporary database behind when SIG#{signal_name} comes while it is #{description}" do
        previous = trap(signal_name, 'DEFAULT') # RSpec has a handler for Ctrl-C
        statement = description == 'created' ? /\ACREATE DATABASE .*_restore_/ : /\ADROP DATABASE .*_restore_/
        settings = db_config.configuration_hash.merge(template: "#{connection.current_database}_template")
        connection.create_database(settings[:template])
        # The server waits for this session before it copies the template
        session = PG.connect(host: settings[:host], port: settings[:port], user: settings[:username], password: settings[:password], dbname: settings[:template]) if description == 'created'
        at_work = "SELECT 1 FROM pg_stat_activity WHERE state = 'active' AND query LIKE 'CREATE DATABASE \"#{connection.current_database}\\_restore\\_%'"
        signal = nil
        subscriber = ActiveSupport::Notifications.subscribe('sql.active_record', Class.new do
          define_method(:start) do |_, _, payload|
            next if signal || !payload[:sql].match?(statement)

            # From a thread, which runs while this one waits for the server
            signal = Thread.new do
              session ? (sleep 0.01 while session.exec(at_work).ntuples.zero?) : sleep(0.005)
              Process.kill(signal_name, Process.pid)
              sleep 0.3 and session.close if session
            end
          end
          define_method(:finish) { |*| signal&.join unless session }
        end.new)
        version = store_unchecked("CREATE TABLE a (x text);\n")

        expect { BetterStructureSql::SchemaVersions.restore(version, db_config: with_settings(db_config, **settings)) }.to raise_error(SignalException, /\A(?:SIG#{signal_name})?\z/) # Interrupt has no message
        signal.join
        sleep 0.01 while connection.select_value(at_work)
        expect(connection.tables).to include('bss_restore_posts')
        expect(temporary_databases).to eq([])
      ensure
        trap(signal_name, previous || 'DEFAULT')
        ActiveSupport::Notifications.unsubscribe(subscriber)
        connection.drop_database(settings[:template])
      end
    end

    it 'leaves the database alone and no temporary one behind when it is stopped before that' do
      version = store_unchecked("ActiveRecord::Schema.define { create_table 'a' }\nraise Interrupt\n", format_type: 'rb')

      expect { BetterStructureSql::SchemaVersions.restore(version, db_config:) }.to raise_error(Interrupt)
      expect(connection.tables).to include('bss_restore_posts')
      expect(temporary_databases).to eq([])
      expect(Dir.children(kept_dir)).to eq([])
    end
  end
end
