# frozen_string_literal: true

require 'rails_helper'
require 'rake'
require 'tmpdir'
require 'better_structure_sql/tasks'

RSpec.describe 'schema diff rake tasks' do
  let(:connection) { ActiveRecord::Base.connection }
  let(:temp_dir)   { Pathname.new(Dir.mktmpdir) }
  let(:config)     { BetterStructureSql.configuration }
  let(:rake_file)  { File.expand_path('../../lib/tasks/better_structure_sql_diff.rake', __dir__) }

  around do |example|
    original_rake = Rake.application
    original_config = BetterStructureSql.configuration
    Rake.application = Rake::Application.new
    BetterStructureSql.configuration = BetterStructureSql::Configuration.new
    Rake::Task.define_task(:environment)
    Rake::Task.define_task('db:load_config')
    example.run
  ensure
    Rake.application = original_rake
    BetterStructureSql.configuration = original_config
    FileUtils.rm_rf(temp_dir)
  end

  before do
    allow(Rails).to receive(:root).and_return(temp_dir)
    allow(BetterStructureSql::Tasks).to receive(:database_names).and_return([])
    load rake_file
  end

  # Nothing listens on port 1
  def unreachable
    { adapter: 'postgresql', host: '127.0.0.1', port: 1, database: 'none' }
  end

  # @return [Array(Integer, String, String)] Exit status, stdout and stderr
  def invoke(task, *)
    status = 0
    original = [$stdout, $stderr]
    $stdout = StringIO.new
    $stderr = StringIO.new
    begin
      Rake::Task[task].invoke(*)
    rescue SystemExit => e
      status = e.status
    end
    [status, $stdout.string, $stderr.string]
  ensure
    $stdout, $stderr = original
  end

  def store_version(content, format_type: 'sql')
    BetterStructureSql::SchemaVersions.store(content:, content_hash: Digest::MD5.hexdigest(content), format_type:, pg_version: '17.0')
  end

  def files_on_disk
    temp_dir.glob('**/*').select(&:file?).to_h { |file| [file.relative_path_from(temp_dir).to_s, [file.read, file.mtime]] }
  end

  it 'keeps one action per task when the file is loaded twice' do
    load rake_file

    expect(Rake::Task.tasks.to_h { |task| [task.name, task.actions.size] })
      .to include('db:schema:verify' => 1, 'db:schema:diff' => 1, 'db:schema:history' => 1)
  end

  it 'documents the exit status of every task' do
    allow(Rake::TaskManager).to receive(:record_task_metadata).and_return(true)
    Rake.application = Rake::Application.new
    load rake_file
    descriptions = %w[verify diff history].map { |task| Rake::Task["db:schema:#{task}"].full_comment }

    expect(descriptions).to all(match(/Exit status: 0 .*, 2 /))
  end

  describe 'db:schema:verify' do
    after { connection.drop_table(:bss_diff_gadgets, if_exists: true) }

    {
      'a single file' => ['db/structure.sql', :chunked],
      'a chunked directory' => ['db/schema', :chunked],
      'a directory with a file per object' => ['db/schema', :per_object]
    }.each do |layout, (path, file_layout)|
      context "with #{layout}" do
        before do
          config.output_path = path
          config.file_layout = file_layout
          config.max_lines_per_file = 5
          BetterStructureSql::Dumper.new.dump(store_version: false)
        end

        it 'exits 0 when it matches the database and touches no file' do
          committed = files_on_disk

          expect(invoke('db:schema:verify')).to eq([0, "--- #{path}\n+++ the database\n\nNo schema changes\n", ''])
          expect(files_on_disk).to eq(committed)
        end

        it 'exits 1 on drift, shows it, says what to run and touches no file' do
          committed = files_on_disk
          connection.create_table(:bss_diff_gadgets) { |table| table.string :name }

          status, output, errors = invoke('db:schema:verify')

          expect([status, errors]).to eq([1, ''])
          expect(output).to match(/^added table bss_diff_gadgets$/)
          expect(output).to end_with(<<~TEXT)

            #{path} does not match the database.
              The database is right: rails db:schema:dump_better, then commit #{path}
              #{path} is right: the database is behind, run its migrations (rails db:migrate)
          TEXT
          expect(files_on_disk).to eq(committed)
        end
      end
    end

    { chunked: :per_object, per_object: :chunked }.each do |committed, configured|
      it "compares a #{committed} directory with a database that is dumped #{configured}, and says that the next dump renames the files" do
        config.output_path = 'db/schema'
        config.file_layout = committed
        BetterStructureSql::Dumper.new.dump(store_version: false)
        config.file_layout = configured

        expect(invoke('db:schema:verify')).to eq([0, <<~TEXT, ''])
          --- db/schema
          +++ the database

          No schema changes

          db/schema was not written with config.file_layout = #{configured.inspect}. Dump again, which renames its files: rails db:schema:dump_better
        TEXT
      end
    end

    it 'names hand-written files instead of comparing them: no dump contains what they do, but a load runs them' do
      config.output_path = 'db/schema'
      BetterStructureSql::Dumper.new.dump(store_version: false)
      temp_dir.join('db/schema/30_custom').mkpath
      temp_dir.join('db/schema/30_custom/grants.sql').write('GRANT SELECT ON users TO PUBLIC;')
      temp_dir.join('db/schema/05_tables/extra.sql').write('CREATE TABLE extra (id int);')

      status, output, = invoke('db:schema:verify')

      expect(status).to eq(0)
      expect(output).to end_with(<<~TEXT)
        No schema changes

        Not compared, because no dump wrote them (rails db:schema:load runs them all the same):
          db/schema/05_tables/extra.sql
          db/schema/30_custom/grants.sql
      TEXT
    end

    it 'exits 2 when there is no schema to compare with' do
      expect(invoke('db:schema:verify'))
        .to eq([2, '', "Could not verify the schema: No schema found at db/structure.sql. Dump it first with: rails db:schema:dump_better\n"])
    end

    it 'exits 2 for a schema it may not read' do
      skip 'root can read everything' if Process.uid.zero?

      temp_dir.join('db').mkpath
      temp_dir.join('db/structure.sql').write('')
      temp_dir.join('db/structure.sql').chmod(0)

      expect(invoke('db:schema:verify')).to match([2, '', %r{\ACould not verify the schema: Cannot read the schema at db/structure.sql: Permission denied}])
    end

    it 'exits 2 for a file that is not UTF-8, and names it' do
      temp_dir.join('db/schema/05_tables').mkpath
      temp_dir.join('db/schema/_header.sql').write('')
      temp_dir.join('db/schema/05_tables/000001.sql').binwrite("COMMENT ON TABLE users IS 'caf\xE9';\n".b)
      config.output_path = 'db/schema'

      expect(invoke('db:schema:verify'))
        .to eq([2, '', "Could not verify the schema: Cannot read the schema at db/schema: 05_tables/000001.sql is not valid UTF-8\n"])
    end

    it 'exits 2 for a Ruby schema' do
      config.output_path = 'db/schema.rb'

      expect(invoke('db:schema:verify')).to eq([2, '', "Could not verify the schema: db/schema.rb is a Ruby schema; only SQL schemas can be verified\n"])
    end
  end

  # An exit status of 1 would tell a scheduled run that the schema drifted
  describe 'when the comparison is impossible' do
    tasks = {
      'db:schema:verify' => ['verify the schema', []],
      'db:schema:diff' => ['compare schemas', %w[1 2]],
      'db:schema:history' => ['read the schema history', %w[users]]
    }

    # A connection handler of its own: the suite's connection would not survive a switch of databases
    def with_database(options)
      handler = ActiveRecord::Base.connection_handler
      ActiveRecord::Base.connection_handler = ActiveRecord::ConnectionAdapters::ConnectionHandler.new
      ActiveRecord::Base.establish_connection(options)
      yield
    ensure
      ActiveRecord::Base.connection_handler.clear_all_connections!(:all)
      ActiveRecord::Base.connection_handler = handler
    end

    before do
      FileUtils.mkdir_p(temp_dir.join('db'))
      File.write(temp_dir.join('db/structure.sql'), 'CREATE TABLE users (id bigint);')
    end

    tasks.each do |task, (action, arguments)|
      it "exits 2 from #{task} when the server cannot be reached" do
        expect(with_database(unreachable) { invoke(task, *arguments) }).to match([2, '', /\ACould not #{action}: .*127\.0\.0\.1/])
      end

      {
        'does not exist' => ActiveRecord::NoDatabaseError, 'refuses the connection' => ActiveRecord::DatabaseConnectionError,
        'closes the connection' => ActiveRecord::ConnectionFailed, 'cancels the query' => ActiveRecord::QueryCanceled,
        'waits for a lock too long' => ActiveRecord::LockWaitTimeout, 'refuses the account a table' => ActiveRecord::StatementInvalid
      }.each do |problem, error|
        it "exits 2 from #{task} when the database #{problem}" do
          allow(BetterStructureSql).to receive(:connection).and_raise(error.new('no answer'))
          allow(BetterStructureSql::SchemaVersion).to receive(:table_exists?).and_raise(error.new('no answer'))

          expect(invoke(task, *arguments)).to eq([2, '', "Could not #{action}: no answer\n"])
        end
      end

      # Exit status 1 is an answer. Rake would use it for a bug as well
      it "exits 2 from #{task} on a bug, with its backtrace" do
        allow(BetterStructureSql).to receive(:connection).and_raise(NoMethodError, 'undefined method x')
        allow(BetterStructureSql::SchemaVersion).to receive(:table_exists?).and_raise(NoMethodError, 'undefined method x')

        expect(invoke(task, *arguments)).to match([2, '', /\ACould not #{action}: \S+\.rb:\d+:in .*undefined method x \(NoMethodError\)\n.*\tfrom .*\.rb:\d+/m])
      end
    end
  end

  describe 'db:schema:verify:<name>' do
    let(:databases) do
      { primary: {}, animals: {}, cache: { schema_dump: false }, gone: unreachable }.map do |name, options|
        ActiveRecord::DatabaseConfigurations::HashConfig.new(
          'test', name.to_s, { adapter: 'sqlite3', database: temp_dir.join("#{name}.sqlite3").to_s, **options }
        )
      end
    end

    # A connection handler of its own: the suite's connection would not survive a switch of databases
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

    before do
      allow(BetterStructureSql::Tasks).to receive(:database_names).and_return(databases.map(&:name))
      allow(ActiveRecord::Tasks::DatabaseTasks).to receive(:db_dir).and_return(temp_dir.join('db').to_s)
      Rake.application.clear
      Rake::Task.define_task(:environment)
      Rake::Task.define_task('db:load_config')
      load rake_file
      FileUtils.mkdir_p(temp_dir.join('db'))
    end

    it 'compares that database with its own schema file' do
      File.write(temp_dir.join('db/animals_structure.sql'), "PRAGMA foreign_keys = OFF;\nPRAGMA defer_foreign_keys = ON;\nCREATE TABLE dogs (id bigint);")

      status, output, errors = invoke('db:schema:verify:animals')

      expect([status, errors]).to eq([1, ''])
      expect(output).to start_with("--- db/animals_structure.sql\n+++ the database\n")
      expect(output).to include('removed table dogs', 'rails db:schema:dump_better:animals')
    end

    it 'exits 2 when the server cannot be reached, and for a database without a schema file or with a Ruby schema' do
      File.write(temp_dir.join('db/gone_structure.sql'), 'CREATE TABLE dogs (id bigint);')
      expect(invoke('db:schema:verify:gone')).to match([2, '', /\ACould not verify the schema: .*127\.0\.0\.1/])
      expect(invoke('db:schema:verify:cache')).to match([2, '', /\ACould not verify the schema: the cache database has no schema file/])

      allow(ActiveRecord::Tasks::DatabaseTasks).to receive(:schema_dump_path).and_return('db/animals_schema.rb')
      expect(invoke('db:schema:verify:animals')).to match([2, '', /\ACould not verify the schema: the animals database has a Ruby schema/])
    end
  end

  describe 'db:schema:diff' do
    let!(:first)  { store_version('CREATE TABLE users (id bigint);') }
    let!(:second) { store_version('CREATE TABLE users (id bigint, name text);') }
    let!(:third)  { store_version("CREATE TABLE users (id bigint, name text);\nCREATE TABLE posts (id bigint);") }

    it 'compares the two latest versions by default' do
      status, output, errors = invoke('db:schema:diff')

      expect([status, errors]).to eq([1, ''])
      expect(output).to match(/\A--- version #{second.id}, .*\n\+\+\+ version #{third.id}, .*\n\nSchema changes: 1 added\n\nadded table posts\n/)
    end

    it 'passes over newer Ruby schemas by default' do
      store_version('ActiveRecord::Schema.define {}', format_type: 'rb')

      expect(invoke('db:schema:diff')).to match([1, /\A--- version #{second.id}, .*\n\+\+\+ version #{third.id}, /, ''])
    end

    it 'compares two given versions in the given order' do
      status, output, = invoke('db:schema:diff', third.id.to_s, first.id.to_s)

      expect(status).to eq(1)
      expect(output).to include('Schema changes: 1 changed, 1 removed (2 destructive)', '! destructive: drops column name', 'removed table posts')
    end

    it 'exits 2 when only the version to compare to is given, as in db:schema:diff[,5]' do
      expect(invoke('db:schema:diff', '', third.id.to_s))
        .to eq([2, '', "Could not compare schemas: Name the version to compare from too: rails \"db:schema:diff[FROM,#{third.id}]\"\n"])
    end

    it 'exits 0 when the versions describe the same schema' do
      expect(invoke('db:schema:diff', first.id.to_s, first.id.to_s)).to match([0, /No schema changes\n\z/, ''])
    end

    it 'compares a version with the database, writing nothing' do
      current = store_version(BetterStructureSql::SchemaDiff.dump)

      expect(invoke('db:schema:diff', current.id.to_s)).to match([0, /\n\+\+\+ the database\n\nNo schema changes\n\z/, ''])
      Rake::Task['db:schema:diff'].reenable
      status, output, = invoke('db:schema:diff', first.id.to_s, 'current')
      expect(status).to eq(1)
      expect(output).to include('added table better_structure_sql_schema_versions', 'removed table users')
      expect(files_on_disk).to be_empty
    end

    it 'exits 2 for a version that does not exist and for a Ruby schema' do
      ruby = store_version('ActiveRecord::Schema.define {}', format_type: 'rb')

      expect(invoke('db:schema:diff', '0', '0')).to eq([2, '', "Could not compare schemas: Version 0 not found. List the stored versions with: rails db:schema:versions\n"])
      Rake::Task['db:schema:diff'].reenable
      expect(invoke('db:schema:diff', ruby.id.to_s, first.id.to_s))
        .to eq([2, '', "Could not compare schemas: Version #{ruby.id} is a Ruby schema; only SQL schemas can be compared\n"])
    end

    it 'exits 2 and says how to go on with fewer than two versions' do
      BetterStructureSql::SchemaVersion.where.not(id: first.id).delete_all
      expect(invoke('db:schema:diff'))
        .to eq([2, '', "Could not compare schemas: Needs two stored SQL versions, found only #{first.id}. Compare it with the database: rails \"db:schema:diff[#{first.id}]\"\n"])

      BetterStructureSql::SchemaVersion.delete_all
      Rake::Task['db:schema:diff'].reenable
      expect(invoke('db:schema:diff')).to eq([2, '', "Could not compare schemas: Needs two stored SQL versions, found 0. Store one with: rails db:schema:store\n"])
    end

    it 'exits 2 and says what a table of version 0.1.0 lacks' do
      allow(BetterStructureSql::SchemaVersions).to receive(:table_exists?).and_raise(BetterStructureSql::SchemaVersionError, 'Table x has no column content_hash')

      expect(invoke('db:schema:diff')).to eq([2, '', "Could not compare schemas: Table x has no column content_hash\n"])
      expect(invoke('db:schema:history', 'users')).to eq([2, '', "Could not read the schema history: Table x has no column content_hash\n"])
    end

    it 'exits 2 and says how to create the versions table when there is none' do
      allow(BetterStructureSql::SchemaVersion).to receive(:table_exists?).and_return(false)

      %w[diff history].each do |task|
        status, output, errors = invoke("db:schema:#{task}", '1')
        expect([status, output]).to eq([2, ''])
        expect(errors).to include("This database has no schema versions table. Create it with:\n  rails generate better_structure_sql:migration\n  rails db:migrate")
      end
    end
  end

  describe 'db:schema:history' do
    let!(:first)  { store_version('CREATE TABLE users (id bigint);') }
    let!(:second) { store_version("CREATE TABLE users (id bigint);\nCREATE VIEW posts AS SELECT 1;") }

    it 'prints every version that changed the object' do
      status, output, errors = invoke('db:schema:history', 'posts')

      expect([status, errors]).to eq([0, ''])
      expect(output).to match(/\Aversion #{second.id}, \d{4}-\d\d-\d\d \d\d:\d\d:\d\d\nadded view posts\n\+CREATE VIEW posts AS SELECT 1;\n\n\z/)
    end

    it 'says when the object is older than the stored versions' do
      expect(first.id).to be < second.id
      expect(invoke('db:schema:history', 'users', 'table')).to eq([0, "users is already in the oldest stored version\n", ''])
    end

    it 'exits 2 for an object no version has, and without a name' do
      expect(invoke('db:schema:history', 'users', 'view')).to eq([2, '', "Could not read the schema history: Not found in any stored version: view users\n"])
      Rake::Task['db:schema:history'].reenable
      expect(invoke('db:schema:history')).to eq([2, '', "Could not read the schema history: Name an object: rails \"db:schema:history[users]\"\n"])
    end
  end
end
