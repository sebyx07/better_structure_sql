# frozen_string_literal: true

require 'rails_helper'
require 'rake'
require 'tmpdir'
require 'better_structure_sql/tasks'

RSpec.describe 'better_structure_sql rake tasks' do
  let(:connection)     { ActiveRecord::Base.connection }
  let(:temp_dir)       { Pathname.new(Dir.mktmpdir) }
  let(:config)         { BetterStructureSql.configuration }
  let(:rake_file)      { File.expand_path('../../lib/tasks/better_structure_sql.rake', __dir__) }
  let(:database_names) { [] } # none: a single database

  around do |example|
    original_rake = Rake.application
    original_config = BetterStructureSql.configuration
    Rake.application = Rake::Application.new
    BetterStructureSql.configuration = BetterStructureSql::Configuration.new
    Rake::Task.define_task(:environment)
    Rake::Task.define_task('db:load_config')
    Rake::Task.define_task('db:check_protected_environments')
    example.run
  ensure
    Rake.application = original_rake
    BetterStructureSql.configuration = original_config
    FileUtils.rm_rf(temp_dir)
  end

  before do
    allow(Rails).to receive(:root).and_return(temp_dir)
    allow(ActiveRecord::Tasks::DatabaseTasks).to receive(:db_dir).and_return(temp_dir.join('db').to_s)
    allow(BetterStructureSql::Tasks).to receive(:database_names).and_return(database_names)
    config.output_path = 'db/structure.sql'
    config.enable_schema_versions = true
    load rake_file
  end

  def invoke(task, *)
    Rake::Task[task].invoke(*)
  end

  # The one failure rule of every task: a message on stderr, nothing on stdout, exit status 1
  def expect_failure(message, task, *)
    expect do
      expect { invoke(task, *) }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }.and output(message).to_stderr
    end.not_to output.to_stdout
  end

  def write_schema(path, content)
    FileUtils.mkdir_p(temp_dir.join(path).dirname)
    File.write(temp_dir.join(path), content)
  end

  def store_version(content, **attributes)
    BetterStructureSql::SchemaVersions.store(
      content:, content_hash: Digest::MD5.hexdigest(content), format_type: 'sql', pg_version: '17.0', **attributes
    )
  end

  def with_env(values)
    stub_const('ENV', ENV.to_h.merge(values))
  end

  describe 'loading the file twice' do
    it 'keeps one action per task, warns about nothing and adds no method to Object' do
      expect { load rake_file }.not_to output.to_stderr

      expect(Rake::Task.tasks.map { |task| [task.name, task.actions.size] }).to include(
        ['db:schema:dump_better', 1], ['db:schema:load_better', 1], ['db:schema:store', 1],
        ['db:schema:versions', 1], ['db:schema:cleanup', 1], ['db:schema:restore', 1]
      )
      expect(Object.private_method_defined?(:format_bytes)).to be false
    end

    it 'defines its tasks also when the application has added something to one of them before' do
      Rake.application = Rake::Application.new
      Rake::Task.define_task('db:schema:dump_better') { nil }
      Rake::Task.define_task(:report, &:itself) # has no source location
      load rake_file

      expect(Rake::Task.tasks.map { |task| [task.name, task.actions.size] }).to include(['db:schema:dump_better', 2], ['db:schema:load_better', 1])
    end
  end

  describe 'db:schema:dump_better' do
    it 'writes the file and reports its size and the time taken' do
      expect { invoke('db:schema:dump_better') }
        .to output(%r{\ASchema dumped to db/structure\.sql\nTotal size: \d+(\.\d\d)? K?B\nObjects: .*\btables=\d+ .*\nTime: \d+\.\d\d s\n\z}).to_stdout

      expect(temp_dir.join('db/structure.sql').read).to include('better_structure_sql_schema_versions')
    end

    it 'reports the number of files of a directory' do
      config.output_path = 'db/schema'

      expect { invoke('db:schema:dump_better') }
        .to output(%r{\ASchema dumped to db/schema\nTotal files: \d+\nTotal size: .+\nObjects: .+\nTime: .+ s\n\z}).to_stdout

      expect(temp_dir.join('db/schema/05_tables')).to be_directory
    end

    it 'shortens an absolute path below the root of the application' do
      config.output_path = temp_dir.join('db/structure.sql')

      expect { invoke('db:schema:dump_better') }.to output(%r{\ASchema dumped to db/structure\.sql\n}).to_stdout
    end

    it 'fails for an invalid configuration' do
      config.max_lines_per_file = 0

      expect_failure(/\AError dumping schema: .*max_lines_per_file must be/, 'db:schema:dump_better')
    end

    it 'does not overwrite a schema.rb with SQL' do
      config.output_path = 'db/schema.rb'
      write_schema('db/schema.rb', 'ActiveRecord::Schema')

      expect_failure(%r{\AError dumping schema: db/schema\.rb is a Ruby schema.*rails db:schema:dump,}, 'db:schema:dump_better')
      expect(temp_dir.join('db/schema.rb').read).to eq('ActiveRecord::Schema')
    end
  end

  describe 'db:schema:load_better' do
    after do
      connection.drop_table(:bss_loaded_better, if_exists: true)
      connection.drop_table(:ar_internal_metadata, if_exists: true)
    end

    def internal_metadata(key)
      connection.select_value("SELECT value FROM ar_internal_metadata WHERE key = #{connection.quote(key)}")
    end

    it 'loads the schema and records the environment and schema checksum like the Rails schema load' do
      write_schema('db/structure.sql', 'CREATE TABLE bss_loaded_better (id bigint);')

      expect { invoke('db:schema:load_better') }
        .to output(%r{\ASchema loaded from db/structure\.sql\nTime: \d+\.\d\d s\n\z}).to_stdout

      expect(connection.table_exists?(:bss_loaded_better)).to be true
      expect(internal_metadata('environment')).to eq('test')
      expect(internal_metadata('schema_sha1')).to eq(Digest::SHA1.hexdigest('CREATE TABLE bss_loaded_better (id bigint);'))
    end

    it 'names the file, the line and the statement that does not load' do
      write_schema('db/structure.sql', "SELECT 1;\n\nCREATE TABEL users (id bigint);\n")

      expect_failure(%r{\AError loading schema: db/structure\.sql:3: .*syntax error.*^Statement: CREATE TABEL users}m, 'db:schema:load_better')
    end

    it 'names the task to run when there is no schema to load' do
      expect_failure(%r{no schema found at db/structure\.sql\. .* rails db:schema:dump_better$}, 'db:schema:load_better')
    end

    it 'runs the Rails protected environment check first' do
      expect(Rake::Task['db:schema:load_better'].prerequisites).to eq(%w[load_config check_protected_environments])
    end
  end

  describe 'with several databases' do
    # Built configurations: Rails would merge DATABASE_URL into a plain hash
    let(:primary_options) { {} }
    let(:databases) do
      { primary: primary_options, animals: {}, cache: { schema_dump: false } }.map do |name, options|
        ActiveRecord::DatabaseConfigurations::HashConfig.new(
          'test', name.to_s, { adapter: 'sqlite3', database: temp_dir.join("#{name}.sqlite3").to_s, **options }
        )
      end
    end
    let(:database_names) { databases.map(&:name) }

    # A connection handler of its own: the suite's connection (an in-memory SQLite
    # database, or an open transaction) would not survive a switch of databases
    around do |example|
      handler = ActiveRecord::Base.connection_handler
      configurations = ActiveRecord::Base.configurations
      ActiveRecord::Base.connection_handler = ActiveRecord::ConnectionAdapters::ConnectionHandler.new
      ActiveRecord::Base.configurations = databases
      ActiveRecord::Base.establish_connection(:test)
      example.run
    ensure
      ActiveRecord::Base.connection_handler.clear_all_connections!(:all)
      ActiveRecord::Base.connection_handler = handler
      ActiveRecord::Base.configurations = configurations
    end

    def on_animals(&)
      db_config = ActiveRecord::Base.configurations.configs_for(env_name: 'test', name: 'animals')
      ActiveRecord::Tasks::DatabaseTasks.with_temporary_connection(db_config, &)
    end

    it 'reads the names from config/database.yml once for all rake files' do
      forget_names = -> { BetterStructureSql::Tasks.instance_variable_set(:@database_names, nil) }
      allow(BetterStructureSql::Tasks).to receive(:database_names).and_call_original
      allow(ActiveRecord::Tasks::DatabaseTasks).to receive(:setup_initial_database_yaml).and_return(databases)
      Rake.application.clear
      forget_names.call

      Dir[File.expand_path('../../lib/tasks/*.rake', __dir__)].each { |file| load file }

      expect(Rake::Task.tasks.map(&:name)).to include(
        'db:schema:dump_better:animals', 'db:schema:load_better:animals', 'db:schema:verify:animals', 'db:schema:doctor:animals'
      )
      expect(ActiveRecord::Tasks::DatabaseTasks).to have_received(:setup_initial_database_yaml).once
    ensure
      forget_names.call
    end

    it 'dumps a named database into the file Rails gives it' do
      connection.create_table(:users)
      on_animals { |animals| animals.create_table(:dogs) }

      expect { invoke('db:schema:dump_better:animals') }.to output(%r{\ASchema dumped to db/animals_structure\.sql\n}).to_stdout

      dump = temp_dir.join('db/animals_structure.sql').read
      expect(dump).to include('"dogs"')
      expect(dump).not_to include('"users"')
    end

    it 'dumps the primary database into config.output_path' do
      connection.create_table(:users)

      expect { invoke('db:schema:dump_better:primary') }.to output(%r{\ASchema dumped to db/structure\.sql\n}).to_stdout

      expect(temp_dir.join('db/structure.sql').read).to include('"users"')
    end

    it 'loads a named database, and only that one' do
      write_schema('db/animals_structure.sql', 'CREATE TABLE dogs (id bigint);')

      expect { invoke('db:schema:load_better:animals') }.to output(%r{\ASchema loaded from db/animals_structure\.sql\n}).to_stdout

      expect(on_animals { |animals| animals.table_exists?(:dogs) }).to be true
      expect(ActiveRecord::Base.connection.table_exists?(:dogs)).to be false
    end

    it 'loads nothing into a named database of a protected environment' do
      write_schema('db/animals_structure.sql', 'CREATE TABLE dogs (id bigint);')
      Rake::Task['db:check_protected_environments'].enhance { raise ActiveRecord::ProtectedEnvironmentError, 'production' }

      expect { invoke('db:schema:load_better:animals') }.to raise_error(ActiveRecord::ProtectedEnvironmentError)

      expect(on_animals { |animals| animals.table_exists?(:dogs) }).to be false
    end

    it 'names the task of that database when there is no schema to load' do
      expect_failure(/no schema found at .* rails db:schema:dump_better:animals$/, 'db:schema:load_better:animals')
    end

    it 'counts the objects by type, without the INSERT of the migration versions' do
      on_animals do |animals|
        animals.create_table(:dogs) { |t| t.string :name, index: true }
        animals.create_table(:schema_migrations, id: false) { |t| t.string :version }
        animals.execute("INSERT INTO schema_migrations VALUES ('20260101000000')")
      end

      expect { invoke('db:schema:dump_better:animals') }.to output(/^Objects: tables=2 indexes=1$/).to_stdout
    end

    it 'detects the adapter of a database that is not the primary one' do
      config.adapter = :postgresql

      expect { invoke('db:schema:dump_better:animals') }.to output(/\ASchema dumped/).to_stdout

      expect(temp_dir.join('db/animals_structure.sql').read).to include('PRAGMA')
    end

    it 'leaves a database with a Ruby schema to Rails' do
      allow(ActiveRecord::Tasks::DatabaseTasks).to receive(:schema_dump_path).and_return('db/animals_schema.rb')

      expect_failure(/\AError loading schema: the animals database has a Ruby schema.*db:schema:load:animals$/, 'db:schema:load_better:animals')
    end

    context 'when config/database.yml gives a database a Ruby schema by its format alone' do
      let(:databases) do
        { primary: {}, animals: { schema_format: 'ruby' } }.map do |name, options|
          ActiveRecord::DatabaseConfigurations::HashConfig.new(
            'test', name.to_s, { adapter: 'sqlite3', database: temp_dir.join("#{name}.sqlite3").to_s, **options }
          )
        end
      end

      it 'refuses to write SQL for it' do
        expect { invoke('db:schema:dump_better:animals') }
          .to raise_error(SystemExit).and output(/the animals database has a Ruby schema, .*animals_schema\.rb/).to_stderr
      end
    end

    it 'fails for a database configured without a schema file' do
      expect_failure(/\AError dumping schema: the cache database has no schema file: schema_dump is false/, 'db:schema:dump_better:cache')
    end

    context 'when that is the primary database' do
      let(:primary_options) { { schema_dump: false } }

      it 'fails as well: the configured path is not used' do
        expect_failure(/\AError dumping schema: the primary database has no schema file: schema_dump is false/, 'db:schema:dump_better:primary')
      end
    end
  end

  # A deploy script may run them in every environment: versioning being off is not a failure
  describe 'tasks that need schema versioning' do
    %w[store versions cleanup].each do |task|
      it "db:schema:#{task} has nothing to do when it is not enabled" do
        config.enable_schema_versions = false

        expect { invoke("db:schema:#{task}") }
          .to output("Schema versioning is not enabled.\nEnable it in config/initializers/better_structure_sql.rb:\n  " \
                     "config.enable_schema_versions = true\n").to_stdout
      end
    end

    it 'db:schema:versions keeps the output for FORMAT=json parseable and gives the hint on stderr' do
      config.enable_schema_versions = false
      with_env('FORMAT' => 'json')

      expect { invoke('db:schema:versions') }
        .to output("[]\n").to_stdout.and output(/\ASchema versioning is not enabled\.\n.*enable_schema_versions = true\n\z/m).to_stderr
    end
  end

  describe 'db:schema:store' do
    it 'fails loudly when there is no schema to store' do
      expect_failure(%r{No schema found at db/structure.sql}, 'db:schema:store')
      expect(BetterStructureSql::SchemaVersion.count).to eq(0)
    end

    it 'stores the dumped schema' do
      write_schema('db/structure.sql', 'SELECT 1;')

      expect { invoke('db:schema:store') }
        .to output(/Stored schema version #\d+\n  Format: sql\n  Mode: single_file\n  Database: \S+\n  Size: 9 bytes\n/).to_stdout
    end

    it 'succeeds without storing an unchanged schema' do
      write_schema('db/structure.sql', 'SELECT 1;')
      version = store_version('SELECT 1;')

      expect { invoke('db:schema:store') }
        .to output(/No schema changes detected\n  Current schema matches version ##{version.id}\n.*Total versions: 1$/m).to_stdout
    end

    it 'keeps the checked-in multi-file schema directory' do
      config.output_path = 'db/schema'
      write_schema('db/schema/05_tables/000001.sql', 'CREATE TABLE users (id bigint);')

      expect { invoke('db:schema:store') }.to output(/Mode: multi_file/).to_stdout

      expect(temp_dir.join('db/schema/05_tables/000001.sql').read).to eq('CREATE TABLE users (id bigint);')
    end
  end

  describe 'db:schema:versions' do
    it 'lists the newest version first in columns as wide as their values' do
      first = store_version('-- one', pg_version: '11.4.2-MariaDB-ubu2404')
      second = store_version('-- two', output_mode: 'multi_file', file_count: 12)
      first.update_columns(created_at: Time.utc(2026, 1, 1, 8, 30))
      second.update_columns(created_at: Time.utc(2026, 1, 2, 8, 30))
      width = [first.id, second.id].map { |id| id.to_s.length }.push(2).max

      expect { invoke('db:schema:versions') }.to output(<<~TABLE).to_stdout

        Schema Versions (2 total)

        #{'ID'.ljust(width)} | Format | Mode        | Files | Database               | Hash     | Created             | Size
        #{'-' * (width + 99)}
        #{second.id.to_s.ljust(width)} | sql    | multi_file  | 12    | 17.0                   | #{second.content_hash[0, 8]} | 2026-01-02 08:30:00 | 6 bytes
        #{first.id.to_s.ljust(width)} | sql    | single_file | -     | 11.4.2-MariaDB-ubu2404 | #{first.content_hash[0, 8]} | 2026-01-01 08:30:00 | 6 bytes
      TABLE
    end

    it 'says how to store the first version' do
      expect { invoke('db:schema:versions') }
        .to output("No schema versions stored yet. Store one with: rails db:schema:store\n").to_stdout
    end

    it 'says how to create the table that a version needs first' do
      allow(BetterStructureSql::SchemaVersion).to receive(:table_exists?).and_return(false)

      expect { invoke('db:schema:versions') }
        .to output(/\ANo schema versions stored yet: this database has no table for schema versions\. Create it with:\n  rails generate better_structure_sql:migration\n  rails db:migrate\n\z/).to_stdout
    end

    it 'prints JSON without the stored schema for FORMAT=json' do
      version = store_version('-- one')
      with_env('FORMAT' => 'json')

      expected = { id: version.id, format_type: 'sql', output_mode: 'single_file', file_count: nil, pg_version: '17.0',
                   content_hash: version.content_hash, created_at: version.reload.created_at.as_json, content_size: 6 }
      expect { invoke('db:schema:versions') }.to output("#{JSON.pretty_generate([expected])}\n").to_stdout
    end

    # Programs read them: from 1.0 on another key, or another order, is a breaking change
    it 'has the same keys in the same order for FORMAT=json, whatever the version of Rails' do
      store_version('-- one')
      with_env('FORMAT' => 'json')
      sorted = Module.new { def serializable_hash(...) = super.sort.to_h } # as another version of Rails has them
      allow(BetterStructureSql::SchemaVersion).to(receive(:instantiate).and_wrap_original { |original, *arguments| original.call(*arguments).extend(sorted) })

      expect { invoke('db:schema:versions') }.to output(satisfy { |json| JSON.parse(json).first.keys == %w[id format_type output_mode file_count pg_version content_hash created_at content_size] }).to_stdout
    end

    it 'says what a table of version 0.1.0 lacks' do
      allow(BetterStructureSql::SchemaVersions).to receive(:table_exists?).and_raise(BetterStructureSql::SchemaVersionError, 'Table x has no column content_hash')

      expect_failure(/\AError listing schema versions: Table x has no column content_hash/, 'db:schema:versions')
    end

    it 'prints an empty JSON array when there is no version' do
      with_env('FORMAT' => 'json')

      expect { invoke('db:schema:versions') }.to output("[]\n").to_stdout
    end

    it 'fails for an unknown FORMAT' do
      with_env('FORMAT' => 'xml')

      expect_failure(/\AUnknown FORMAT=xml\. Use FORMAT=json/, 'db:schema:versions')
    end
  end

  describe 'db:schema:cleanup' do
    it 'deletes the versions beyond the limit' do
      3.times { |index| store_version("-- #{index}") }
      config.schema_versions_limit = 1

      expect { invoke('db:schema:cleanup') }
        .to output("Deleted 2 old version(s)\nRetained 1 version(s)\nRetention limit: 1\n").to_stdout
    end

    it 'does not terminate the rake run when retention is unlimited' do
      config.schema_versions_limit = 0

      expect { invoke('db:schema:cleanup') }.to output(/unlimited/).to_stdout
    end

    it 'fails for a negative limit instead of deleting every version' do
      store_version('-- one')
      config.schema_versions_limit = -1

      expect_failure(/\AError cleaning up schema versions: .*schema_versions_limit must be/, 'db:schema:cleanup')
      expect(BetterStructureSql::SchemaVersion.count).to eq(1)
    end
  end

  describe 'db:schema:restore' do
    before { allow(ActiveRecord::Tasks::DatabaseTasks).to receive(:purge) }

    it 'restores the version and says into which database' do
      version = store_version('-- one')
      with_env('CONFIRM' => '1')
      allow(BetterStructureSql::SchemaVersions).to receive(:restore)

      expect { invoke('db:schema:restore', version.id) }
        .to output(/\ASchema version #{version.id} restored into .+\n  Format: sql\n  Mode: single_file\n  Database: 17\.0\n/).to_stdout
      expect(BetterStructureSql::SchemaVersions).to have_received(:restore).with(version, db_config: ActiveRecord::Base.connection_db_config)
    end

    it 'refuses to replace the database schema without CONFIRM=1' do
      version = store_version('CREATE TABLE bss_restored_single (id bigint);')

      expect_failure(/drops every table and all data.*CONFIRM=1/m, 'db:schema:restore', version.id)
      expect(ActiveRecord::Tasks::DatabaseTasks).not_to have_received(:purge)
      expect(connection.table_exists?('bss_restored_single')).to be false
    end

    it 'runs the Rails protected environment check first' do
      expect(Rake::Task['db:schema:restore'].prerequisites).to eq(%w[environment check_protected_environments])
    end

    # The database would read "1abc" as 1, and restore a version nobody asked for
    it 'accepts nothing but the number of a version' do
      version = store_version('-- one')
      with_env('CONFIRM' => '1')

      ["#{version.id}abc", "#{version.id}.5", "-#{version.id}", "#{version.id}\n", 'latest', '', nil].each do |id|
        Rake::Task['db:schema:restore'].reenable
        expect_failure(/\AUsage: CONFIRM=1 rails db:schema:restore\[VERSION_ID\]\. .* rails db:schema:versions$/, 'db:schema:restore', id)
      end
      expect(ActiveRecord::Tasks::DatabaseTasks).not_to have_received(:purge)
    end

    it 'fails for an unknown version before touching the database' do
      with_env('CONFIRM' => '1')

      too_large_for_an_id = '9' * 30
      ['0', too_large_for_an_id].each do |id|
        Rake::Task['db:schema:restore'].reenable
        expect_failure(/\AVersion #{id} not found\. .* rails db:schema:versions$/, 'db:schema:restore', id)
      end
      expect(ActiveRecord::Tasks::DatabaseTasks).not_to have_received(:purge)
    end

    it 'says how to create the table of the versions when there is none' do
      allow(BetterStructureSql::SchemaVersion).to receive(:table_exists?).and_return(false)

      expect_failure(/\AVersion 5 not found: this database has no table for schema versions\. Create it with:\n  rails generate better_structure_sql:migration\n  rails db:migrate$/,
                     'db:schema:restore', '5')
    end

    it 'fails when the stored schema does not load' do
      version = store_version('-- one')
      with_env('CONFIRM' => '1')
      allow(BetterStructureSql::SchemaVersions).to receive(:restore).and_raise(BetterStructureSql::SchemaLoader::LoadError, 'schema.sql:3: boom')

      expect_failure(/\AError restoring schema version #{version.id}: schema\.sql:3: boom$/, 'db:schema:restore', version.id)
    end
  end
end
