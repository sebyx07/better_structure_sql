# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'
require 'better_structure_sql/railtie'

RSpec.describe BetterStructureSql::Railtie do
  let(:temp_dir) { Pathname.new(Dir.mktmpdir) }
  let(:config)   { BetterStructureSql.configuration }
  let(:app)      { Struct.new(:config).new(app_config) }
  let(:app_config) do
    Struct.new(:active_record, :watchable_files, :watchable_dirs, :file_watcher)
          .new(ActiveSupport::OrderedOptions.new, [], {}, ActiveSupport::FileUpdateChecker)
  end

  # Rails' own DatabaseTasks on an object of its own, so the one the suite uses stays as Rails made it
  let(:tasks) do
    Object.new.extend(ActiveRecord::Tasks::DatabaseTasks).tap do |object|
      [
        BetterStructureSql::MigrationPatch::DatabaseTasksPatch,
        described_class::DatabaseTasksExtension,
        described_class::DatabaseTasksLoadExtension,
        described_class::DatabaseTasksPathExtension
      ].each { |extension| object.singleton_class.prepend(extension) }
    end
  end

  let(:primary) { db_config('primary') }
  let(:animals) { db_config('animals') }

  def db_config(name, **options)
    database = temp_dir.join("#{name}.sqlite3").to_s
    ActiveRecord::DatabaseConfigurations::HashConfig.new('test', name, { adapter: 'sqlite3', database:, **options })
  end

  # A connection handler of its own: the suite's connection (an in-memory SQLite
  # database, or an open transaction) would not survive a switch of databases
  around do |example|
    original = { configuration: BetterStructureSql.configuration, format: ActiveRecord.schema_format, handler: ActiveRecord::Base.connection_handler }
    BetterStructureSql.configuration = BetterStructureSql::Configuration.new
    ActiveRecord.schema_format = :sql
    ActiveRecord::Base.connection_handler = ActiveRecord::ConnectionAdapters::ConnectionHandler.new
    ActiveRecord::Base.establish_connection(primary)
    example.run
  ensure
    ActiveRecord::Base.connection_handler.clear_all_connections!(:all)
    ActiveRecord::Base.connection_handler = original[:handler]
    ActiveRecord.schema_format = original[:format]
    BetterStructureSql.configuration = original[:configuration]
    FileUtils.rm_rf(temp_dir)
  end

  before do
    allow(Rails).to receive(:root).and_return(temp_dir)
    allow(ActiveRecord::Tasks::DatabaseTasks).to receive(:db_dir).and_return(temp_dir.join('db').to_s)
    temp_dir.join('db').mkpath
    config.output_path = 'db/schema'
  end

  def write_schema(name, content = '')
    temp_dir.join('db', name).tap { |path| path.write(content) }
  end

  describe '.extend_rails' do
    let(:rails_tasks) { Object.new.extend(ActiveRecord::Tasks::DatabaseTasks) }

    before do
      stub_const('ActiveRecord::Tasks::DatabaseTasks', rails_tasks)
      allow(BetterStructureSql::MigrationPatch).to receive(:apply!)
      ActiveRecord.schema_format = :ruby
    end

    def extensions
      rails_tasks.singleton_class.ancestors.take_while { |ancestor| ancestor != rails_tasks.singleton_class }
    end

    it 'resolves path and format before anything else when both options are on' do
      config.replace_default_dump = config.replace_default_load = true
      2.times { described_class.extend_rails(app) }

      expect(extensions).to eq([
        described_class::DatabaseTasksPathExtension,
        described_class::DatabaseTasksLoadExtension,
        described_class::DatabaseTasksExtension
      ])
      expect([ActiveRecord.schema_format, app_config.active_record.schema_format]).to eq(%i[sql sql])
    end

    it 'keeps the schema format of the application when only loading is replaced' do
      config.replace_default_load = true
      described_class.extend_rails(app)

      expect(extensions).to eq([described_class::DatabaseTasksPathExtension, described_class::DatabaseTasksLoadExtension])
      expect([ActiveRecord.schema_format, app_config.active_record.schema_format]).to eq([:ruby, nil])
    end

    it 'leaves the tasks of Rails alone by default' do
      described_class.extend_rails(app)

      expect(extensions).to be_empty
      expect(app_config.watchable_dirs).to be_empty
    end

    it 'leaves schema.rb to Rails' do
      config.replace_default_dump = config.replace_default_load = true
      config.output_path = 'db/schema.rb'
      described_class.extend_rails(app)

      expect(extensions).to be_empty
      expect(ActiveRecord.schema_format).to eq(:ruby)
    end

    it 'watches a custom schema file, as Rails watches db/structure.sql' do
      config.replace_default_dump = true
      config.output_path = 'db/custom.sql'
      described_class.extend_rails(app)

      expect(app_config).to have_attributes(watchable_files: [temp_dir.join('db/custom.sql').to_s], watchable_dirs: {})
    end

    describe 'with a schema directory, which Rails checks for changes on every request' do
      let(:watcher) { ActiveSupport::FileUpdateChecker.new(app_config.watchable_files, app_config.watchable_dirs) { nil } }

      before do
        config.replace_default_dump = true
        described_class.extend_rails(app)
        write_dump('05_tables/users.sql' => 'one column', '20_migrations/000001.sql' => 'version 1')
        # Two writes within a few milliseconds get the same mtime
        minute_ago = Time.current.to_i - 60
        temp_dir.glob('db/schema/**/*').each { |path| path.utime(minute_ago, minute_ago) }
        watcher
      end

      # The way FileWriter does it: files that did not change are left alone
      def write_dump(files)
        files.each do |name, content|
          path = temp_dir.join('db/schema', name).tap { |file| file.dirname.mkpath }
          BetterStructureSql::FileWriter.new.send(:write_file, path.to_s, content)
        end
      end

      it 'sees a dump that changed a table but no migration version, as after db:migrate:redo' do
        write_dump('05_tables/users.sql' => 'two columns', '20_migrations/000001.sql' => 'version 1')

        expect(watcher).to be_updated
      end

      it 'sees a section the first dump did not have' do
        write_dump('09_triggers/users.sql' => 'a trigger')

        expect(watcher).to be_updated
      end

      it 'sees a dump that changed only the header' do
        write_dump('_header.sql' => 'SET search_path TO public;')

        expect(watcher).to be_updated
      end

      it 'stays quiet when a dump changed nothing' do
        write_dump('05_tables/users.sql' => 'one column', '20_migrations/000001.sql' => 'version 1')

        expect(watcher).not_to be_updated
      end

      it 'looks at the section directories, not at the files in them, of which there can be thousands' do
        expect(app_config.watchable_files.size).to be < 20
        expect(app_config.watchable_dirs).to be_empty
      end
    end

    # ActiveSupport::EventedFileUpdateChecker needs the listen gem. It hears of changed files, never of a changed
    # directory, and compares them with watchable_dirs
    it 'watches the files of a schema directory when Rails waits for events instead of checking' do
      app_config.file_watcher = Class.new
      config.replace_default_dump = true
      described_class.extend_rails(app)

      expect(app_config).to have_attributes(watchable_files: [], watchable_dirs: { temp_dir.join('db/schema').to_s => [:sql] })
    end
  end

  describe 'schema_dump_path' do
    # A String, as Rails returns: psql does not take a Pathname when only the dump is replaced
    it 'uses the configured output path for the primary database' do
      expect(tasks.schema_dump_path(primary, :sql)).to eq(temp_dir.join('db/schema').to_s)
    end

    it "falls back to the database's own schema format" do
      expect(tasks.schema_dump_path(primary)).to eq(temp_dir.join('db/schema').to_s)
    end

    it 'keeps a separate Rails path for secondary databases' do
      expect(tasks.schema_dump_path(animals, 'sql')).to eq(temp_dir.join('db/animals_structure.sql').to_s)
    end

    it 'leaves the ruby format alone' do
      expect(tasks.schema_dump_path(primary, :ruby)).to eq(temp_dir.join('db/schema.rb').to_s)
    end

    it 'respects schema_dump: false' do
      expect(tasks.schema_dump_path(db_config('primary', schema_dump: false), :sql)).to be_nil
    end

    it 'respects the SCHEMA environment variable' do
      ENV['SCHEMA'] = 'db/custom.sql'

      expect(tasks.schema_dump_path(primary, :sql)).to eq('db/custom.sql')
    ensure
      ENV.delete('SCHEMA')
    end

    describe 'for a secondary database with a Ruby schema, as the Solid gems install it' do
      let!(:cache_schema) { write_schema('cache_schema.rb') }
      let(:cache)         { db_config('cache') }

      it 'keeps the Ruby schema' do
        expect(tasks.schema_dump_path(cache, :sql)).to eq(cache_schema.to_s)
      end

      it 'prefers a SQL schema that exists' do
        cache_structure = write_schema('cache_structure.sql')

        expect(tasks.schema_dump_path(cache, :sql)).to eq(cache_structure.to_s)
      end

      it 'switches to SQL with schema_format: sql in database.yml' do
        expect(tasks.schema_dump_path(db_config('cache', schema_format: 'sql'), :sql)).to end_with('db/cache_structure.sql')
      end

      it 'switches to SQL with SCHEMA_FORMAT=sql' do
        ENV['SCHEMA_FORMAT'] = 'sql'

        expect(tasks.schema_dump_path(cache, :sql)).to end_with('db/cache_structure.sql')
      ensure
        ENV.delete('SCHEMA_FORMAT')
      end

      it 'does not apply to the primary database' do
        write_schema('schema.rb')

        expect(tasks.schema_dump_path(primary, :sql)).to eq(temp_dir.join('db/schema').to_s)
      end
    end
  end

  describe 'dumping and loading' do
    let(:cache) { db_config('cache') }

    before { config.file_layout = :per_object }

    # A new pool each time: DatabaseCleaner holds a transaction open on the current one
    def on(db_config, &)
      ActiveRecord::Tasks::DatabaseTasks.with_temporary_connection(db_config, clobber: true, &)
    end

    def tables(db_config)
      on(db_config) { |connection| connection.tables - %w[ar_internal_metadata schema_migrations] }
    end

    it 'dumps each database through its own connection into its own path' do
      on(primary) { |connection| connection.create_table(:users) }
      on(animals) { |connection| connection.create_table(:dogs) }

      [primary, animals].each { |database| tasks.dump_schema(database, :sql) }

      dumps = %w[schema/05_tables/users.sql animals_structure.sql].map { |path| temp_dir.join('db', path).read }
      expect(dumps.map { |sql| sql.scan(/"(?:users|dogs)"/).uniq }).to eq([['"users"'], ['"dogs"']])
    end

    it 'dumps a secondary database into a directory of its own when schema_dump names one' do
      kennel = db_config('animals', schema_dump: 'animals_schema')
      on(kennel) { |connection| connection.create_table(:dogs) }

      tasks.dump_schema(kennel)
      on(kennel) { |connection| connection.drop_table(:dogs) }
      on(kennel) { tasks.load_schema(kennel) }

      expect(temp_dir.join('db/animals_schema/05_tables/dogs.sql')).to exist
      expect(tables(kennel)).to eq(['dogs'])
    end

    it 'detects the adapter of a secondary database, whatever the primary one is configured to be' do
      config.adapter = :postgresql

      expect { tasks.dump_schema(animals, :sql) }.not_to raise_error
      expect(config.adapter).to eq(:postgresql)
    end

    it 'does not change the global configuration' do
      tasks.dump_schema(animals, :sql)

      expect(config.output_path).to eq('db/schema')
    end

    it 'writes nothing for a database with schema_dump: false, even with SCHEMA set' do
      ENV['SCHEMA'] = temp_dir.join('db/custom.sql').to_s
      tasks.dump_schema(db_config('animals', schema_dump: false), :sql)

      expect(temp_dir.glob('db/*')).to be_empty
    ensure
      ENV.delete('SCHEMA')
    end

    it 'delegates the ruby format to Rails' do
      on(primary) { tasks.dump_schema(primary, :ruby) }

      expect(temp_dir.join('db/schema.rb').read).to include('ActiveRecord::Schema')
      expect(temp_dir.join('db/schema')).not_to exist
    end

    it 'loads and dumps the Ruby schema of a secondary database through Rails' do
      cache_schema = write_schema('cache_schema.rb', <<~RUBY)
        ActiveRecord::Schema[7.1].define(version: 1) { create_table('solid_cache_entries') }
      RUBY
      on(cache) { tasks.load_schema(cache, :sql) }

      expect(tables(cache)).to eq(['solid_cache_entries'])

      on(cache) { |connection| connection.create_table(:more) }
      on(cache) { tasks.dump_schema(cache, :sql) }

      expect(cache_schema.read).to include('create_table "more"')
      expect(temp_dir.join('db/cache_structure.sql')).not_to exist
    end

    # For the databases of parallel tests Rails asks for the path first, then passes it on with the default format
    it 'loads the Ruby schema of a secondary database when Rails passes its path on as SQL' do
      cache_schema = write_schema('cache_schema.rb', "ActiveRecord::Schema[7.1].define(version: 1) { create_table('entries') }\n")
      on(cache) { tasks.load_schema(cache, :sql, cache_schema.to_s) }

      expect(tables(cache)).to eq(['entries'])
    end

    it 'loads a file as SQL when it is asked for SQL, whatever the name of the file' do
      backup = write_schema('backup.rb', "CREATE TABLE entries (id integer);\n")
      on(cache) { tasks.load_schema(cache, :sql, backup.to_s) }

      expect(tables(cache)).to include('entries')
    end

    it 'loads the file that SCHEMA names in the format asked for, and writes no SQL into a .rb file' do
      backup = write_schema('backup.rb', "CREATE TABLE entries (id integer);\n")
      ENV['SCHEMA'] = backup.to_s
      on(cache) { tasks.load_schema(cache, :sql, ENV.fetch('SCHEMA')) }

      expect(tables(cache)).to include('entries')
      expect { on(cache) { tasks.dump_schema(cache, :sql) } }
        .to raise_error(BetterStructureSql::ConfigurationError, /backup\.rb, a Ruby schema that Rails writes/)
      expect(backup.read).to eq("CREATE TABLE entries (id integer);\n")
    ensure
      ENV.delete('SCHEMA')
    end

    it 'stores no schema version, which is a task of its own' do
      config.enable_schema_versions = true
      allow(BetterStructureSql::SchemaVersions).to receive(:store_current)
      tasks.dump_schema(primary, :sql)

      expect(temp_dir.join('db/schema/_header.sql')).to exist
      expect(BetterStructureSql::SchemaVersions).not_to have_received(:store_current)
    end

    describe 'structure_load of a database other than the connected one' do
      let(:tasks_with_defaults) do
        Object.new.extend(ActiveRecord::Tasks::DatabaseTasks).extend(BetterStructureSql::MigrationPatch::DatabaseTasksPatch)
      end

      it 'loads a file into the database it is given' do
        tasks.structure_load(animals, write_schema('extra.sql', 'CREATE TABLE extra (id integer);').to_s)

        expect([tables(animals), tables(primary)]).to eq([['extra'], []])
        expect(ActiveRecord::Base.connection_db_config).to eq(primary)
      end

      it 'loads a directory into the database it is given, replace_default_load or not' do
        temp_dir.join('db/extra/05_tables').mkpath
        write_schema('extra/05_tables/extra.sql', 'CREATE TABLE extra (id integer);')
        tasks_with_defaults.structure_load(animals, temp_dir.join('db/extra').to_s)

        expect([tables(animals), tables(primary)]).to eq([['extra'], []])
      end
    end

    it 'loads the schema of the database it is asked for' do
      write_schema('animals_structure.sql', 'CREATE TABLE dogs (id integer); CREATE TABLE cats (id integer);')
      on(animals) { tasks.load_schema(animals, :sql) }

      expect(tables(animals)).to contain_exactly('cats', 'dogs')
      expect(tables(primary)).to be_empty
    end
  end

  # What the gem overrides in Rails and what it relies on. Rails calls these methods
  # nodoc or private: a version that renames or reorders them has to fail here.
  describe 'the Rails methods behind the extensions' do
    let(:rails_tasks) { ActiveRecord::Tasks::DatabaseTasks }
    let(:overridden) do
      {
        schema_dump_path: %i[db_config format],
        load_schema: %i[db_config format file],
        dump_schema: %i[db_config format],
        structure_load: %i[configuration arguments],
        check_schema_file: %i[filename],
        schema_sha1: %i[file]
      }
    end

    def all_instance_methods(mod, inherit)
      mod.instance_methods(inherit) + mod.private_instance_methods(inherit)
    end

    it 'finds the DatabaseTasks methods it overrides, with the parameters it expects' do
      expect(overridden.keys.index_with { |name| rails_tasks.instance_method(name).parameters.map(&:last) }).to eq(overridden)
    end

    it 'overrides no other method, not even with a private helper' do
      extensions = [
        described_class::DatabaseTasksPathExtension,
        described_class::DatabaseTasksExtension,
        described_class::DatabaseTasksLoadExtension,
        BetterStructureSql::MigrationPatch::DatabaseTasksPatch
      ]
      defined = extensions.flat_map { |extension| all_instance_methods(extension, false) }

      expect(defined & all_instance_methods(rails_tasks, true)).to match_array(overridden.keys)
    end

    it 'finds the methods it calls' do
      expect(rails_tasks.instance_method(:with_temporary_connection).parameters).to include(%i[req db_config], %i[key clobber])
      expect(rails_tasks.instance_method(:schema_up_to_date?).parameters.map(&:last).values_at(0, 2)).to eq(%i[configuration file])
      expect(rails_tasks.instance_method(:purge).arity).to eq(1)
    end

    it 'finds what maintain_test_schema! overrides and calls' do
      migration = ActiveRecord::Migration.singleton_class

      expect(migration.instance_method(:maintain_test_schema!).arity).to eq(0)
      expect(migration.instance_method(:check_pending_migrations).arity).to be <= 0
    end
  end
end
