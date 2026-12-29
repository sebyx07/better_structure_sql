# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

RSpec.describe BetterStructureSql::Doctor do
  let(:connection) { ActiveRecord::Base.connection }
  let(:adapter)    { BetterStructureSql::Adapters::Registry.adapter_for(connection) }
  let(:root)       { Pathname.new(Dir.mktmpdir).realpath }
  let(:config)     { BetterStructureSql::Configuration.new }
  let(:routes)     { ActionDispatch::Routing::RouteSet.new } # the request specs mount the engine in the real ones

  before do
    allow(Rails).to receive(:root).and_return(root)
    allow(Rails.application).to receive(:routes).and_return(routes)
    allow(BetterStructureSql::Adapters::Registry).to receive(:adapter_for).with(connection, adapter_override: :auto).and_return(adapter)
    write('db/structure.sql')
  end

  after { FileUtils.rm_rf(root) }

  def write(path, content = '-- SQL')
    root.join(path).dirname.mkpath
    root.join(path).write(content)
  end

  def findings
    described_class.new(config, connection).findings
  end

  def messages(severity)
    findings.select { |finding| finding.severity == severity }.map(&:message)
  end

  it 'finds nothing wrong with the defaults and a dump on disk' do
    expect(findings).to eq([])
  end

  it 'checks nothing with an invalid configuration' do
    config.output_path = ' '

    expect { findings }.to raise_error(BetterStructureSql::ConfigurationError, /output_path cannot be blank/)
  end

  describe 'undumped objects' do
    def undumped(*objects)
      allow(adapter).to receive(:fetch_undumped_objects).and_return(objects)
    end

    it 'groups them by type and reason' do
      undumped({ type: 'operator', name: '=== (int, int)', reason: 'not supported' },
               { type: 'operator', name: '!== (int, int)', reason: 'not supported' },
               { type: 'schema', name: 'auth', reason: 'only schema public is dumped; it has 2 tables' })

      expect(messages(:warning)).to eq(
        [
          'Not in the dump: operators === (int, int), !== (int, int) (not supported)',
          'Not in the dump: schema auth (only schema public is dumped; it has 2 tables)'
        ]
      )
    end

    it 'puts one that breaks the dump first, as an error' do
      undumped({ type: 'operator', name: '===', reason: 'not supported' },
               { type: 'schema', name: 'auth', reason: 'it has 2 tables', error: 'The dump does not load: view v needs it' })

      expect(findings.map(&:severity)).to eq(%i[error warning])
      expect(messages(:error)).to eq(['Not in the dump: schema auth (it has 2 tables). The dump does not load: view v needs it'])
    end

    it 'only mentions what belongs to the server or an account' do
      undumped({ type: 'grants', name: 'on 2 relations', reason: 'roles belong to the server' })

      expect(findings.sole).to have_attributes(severity: :info, message: 'Not in the dump: grants on 2 relations (roles belong to the server)')
    end

    it 'prefers the fix that comes with an object' do
      undumped({ type: 'invalid index', name: 'users_name', reason: 'its build failed', fix: 'REINDEX it' })

      expect(findings.sole).to have_attributes(severity: :warning, fix: 'REINDEX it')
    end

    it 'lists the first ten names' do
      undumped(*(1..12).map { |number| { type: 'cast', name: "c#{number}", reason: 'not supported' } })

      expect(messages(:warning)).to eq(['Not in the dump: casts c1, c2, c3, c4, c5, c6, c7, c8, c9, c10 and 2 more (not supported)'])
    end
  end

  describe 'include_* toggles' do
    it 'names the objects a disabled one leaves out' do
      connection.execute('CREATE VIEW doctor_view AS SELECT 1 AS id')
      config.include_views = false
      config.include_triggers = false

      expect(messages(:warning)).to eq(['config.include_views = false leaves out doctor_view'])
    end

    it 'tells domains from other custom types' do
      allow(adapter).to receive(:fetch_custom_types).and_return([{ name: 'email', type: 'domain' }, { name: 'mood', type: 'enum' }])

      config.include_custom_types = false
      expect(messages(:warning)).to eq(['config.include_custom_types = false leaves out mood'])

      config.include_custom_types = true
      config.include_domains = false
      expect(messages(:warning)).to eq(['config.include_domains = false leaves out email'])
    end

    it 'covers every toggle' do
      toggles = BetterStructureSql::Configuration::TOGGLES.grep(/\Ainclude_/)

      expect(described_class.module_eval('HIDING_TOGGLES', __FILE__, __LINE__).keys).to match_array(toggles)
    end
  end

  it 'reports kinds of objects the database hides from the account' do
    allow(adapter).to receive(:fetch_hidden_kinds).and_return('triggers' => 'TRIGGER on the database')

    expect(findings.sole).to have_attributes(
      severity: :warning,
      message: 'The database hides triggers from this account, so a dump misses them without an error',
      fix: 'Grant the account TRIGGER on the database, or dump with another account'
    )
  end

  describe 'the versions of the migrations' do
    # As the role, in a savepoint: the query that fails would end the transaction of the example
    def as_reader(*grants)
      skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i)

      connection.execute(['CREATE ROLE "bss doctor"; GRANT USAGE ON SCHEMA public TO "bss doctor"', *grants].join('; '))
      connection.execute('SET LOCAL ROLE "bss doctor"')
      yield
    ensure
      connection.execute('RESET ROLE')
    end

    def dump
      settings = BetterStructureSql::Configuration.new.tap { |other| other.output_path = root.join('dump.sql').to_s }
      connection.transaction(requires_new: true) { BetterStructureSql::Dumper.new(settings, connection).dump(store_version: false) }
    end

    it 'are an error when the account may not read them, because a dump fails' do
      as_reader do
        expect { dump }.to raise_error(ActiveRecord::StatementInvalid, /permission denied for table schema_migrations/)
        # The grants themselves are left out of a dump, which is no error
        expect(findings.reject { |finding| finding.severity == :info }.sole).to have_attributes(
          severity: :error,
          message: 'This account may not read schema_migrations, so a dump fails',
          fix: 'As the owner of the table: GRANT SELECT ON schema_migrations TO "bss doctor". Or dump with another account'
        )
      end
    end

    it 'are none when the privilege is for the table, or for the column alone' do
      as_reader('GRANT SELECT (version) ON schema_migrations TO "bss doctor"') do
        expect { dump }.not_to raise_error
        expect(messages(:error)).to eq([])
      end
    end

    it 'do not turn another error into a missing privilege' do
      allow(connection).to receive(:select_value).and_call_original
      allow(connection).to receive(:select_value).with(/FROM schema_migrations/).and_raise(ActiveRecord::QueryCanceled, 'timeout')

      expect { findings }.to raise_error(ActiveRecord::QueryCanceled)
    end
  end

  it 'reports a server whose version is not recognized' do
    allow(adapter).to receive(:database_version).and_return('unknown')

    expect(messages(:warning)).to contain_exactly(/version of the database server is not recognized/)
  end

  it 'reports objects that need each other' do
    skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i)

    connection.execute(<<~SQL)
      CREATE FUNCTION doctor_a(int) RETURNS int LANGUAGE sql BEGIN ATOMIC SELECT 1; END;
      CREATE FUNCTION doctor_b(int) RETURNS int LANGUAGE sql BEGIN ATOMIC SELECT doctor_a(1); END;
      CREATE OR REPLACE FUNCTION doctor_a(int) RETURNS int LANGUAGE sql BEGIN ATOMIC SELECT doctor_b(1); END;
    SQL

    expect(messages(:error)).to eq(
      ['These objects need each other, so no order of their statements loads: function doctor_a(integer), function doctor_b(integer)']
    )
  end

  describe 'output path' do
    it 'says how to create a missing dump' do
      root.join('db/structure.sql').delete

      expect(findings.sole).to have_attributes(severity: :warning, message: 'There is no dump at db/structure.sql', fix: 'Run rails db:schema:dump_better')
    end

    it 'accepts a directory with a dump and reports one without' do
      config.output_path = root.join('db/schema')
      expect(messages(:warning)).to eq(['There is no dump at db/schema'])

      write('db/schema/_header.sql')
      expect(findings).to eq([])
    end

    it 'reports a file where a directory is configured, and the reverse' do
      config.output_path = 'db/schema'
      write('db/schema')
      expect(messages(:error)).to eq(['db/schema is a file, but a path without extension names a directory'])

      config.output_path = 'db/other.sql'
      root.join('db/other.sql').mkpath
      expect(messages(:error)).to eq(['db/other.sql is a directory, but a path with an extension names a file'])
    end

    it 'reports a file where the dump needs a directory' do
      config.output_path = 'db/structure.sql/schema.sql'
      expect(findings.sole).to have_attributes(
        severity: :error, message: 'db/structure.sql is a file, but a dump needs a directory there', fix: 'Change config.output_path, or move the file away'
      )

      config.output_path = 'db/schema'
      write('db/schema/_header.sql')
      write('db/schema/05_tables')
      expect(messages(:error)).to eq(['db/schema/05_tables is a file, but a dump needs a directory there'])
    end

    it 'reports a directory the dump cannot write to' do
      skip 'root can write everywhere' if Process.uid.zero?

      config.output_path = 'db/schema'
      write('db/schema/_header.sql')
      write('db/schema/05_tables/000001.sql')
      root.join('db/schema/05_tables').chmod(0o555)

      expect(messages(:error)).to eq(['A dump cannot write to db/schema/05_tables'])
    ensure
      root.glob('db/schema/05_tables').each { |directory| directory.chmod(0o755) }
    end
  end

  # Checked against `git check-ignore` with random patterns while this was written
  describe 'git' do
    before { root.join('.git/info').mkpath }

    {
      'db/structure.sql' => true, '/db/*.sql' => true, "*.sql\n" => true, 'db/' => true, "# comment\n\ndb/** " => true, '**/structure.sql' => true,
      '/structure.sql' => false, 'structure.sql/' => false, '#db/structure.sql' => false, "*.sql\n!structure.sql" => false, "db\n!structure.sql" => true
    }.each do |rules, ignored|
      it "#{ignored ? 'reports' : 'does not report'} a file with the rules #{rules.inspect}" do
        write('.gitignore', rules)

        expect(messages(:warning).size).to eq(ignored ? 1 : 0)
      end
    end

    it 'names the file, line and pattern' do
      write('.gitignore', "log\n")
      write('db/.gitignore', "seeds\n*.sql\n")

      expect(messages(:warning)).to eq(['Git ignores db/structure.sql (db/.gitignore:2: *.sql), so the dump is not committed'])
    end

    it 'accepts an ignored file that was added with --force' do
      write('.gitignore', '*.sql')
      write('.git/index', "DIRC\0\x10db/structure.sql\0\0")

      expect(findings).to eq([])
    end

    it 'does not take the added file of an engine for the ignored one of the application' do
      write('.gitignore', '/db/structure.sql')
      write('.git/index', "DIRC\0\x1Dengines/shop/db/structure.sql\0\0")

      expect(messages(:warning)).to eq(['Git ignores db/structure.sql (.gitignore:1: /db/structure.sql), so the dump is not committed'])
    end

    it 'reports a directory whose files are ignored, even when some were added with --force' do
      config.output_path = 'db/schema'
      write('db/schema/_header.sql')
      write('.git/info/exclude', '*.sql')
      write('.git/index', "DIRC\0\x1Edb/schema/05_tables/000001.sql\0\0")

      expect(messages(:warning)).to eq(['Git ignores db/schema (.git/info/exclude:1: *.sql), so the dump is not committed'])
    end
  end

  describe 'dumps in another layout' do
    def write_dump(directory, extra_files = {})
      write("#{directory}/_header.sql")
      write("#{directory}/_manifest.json", '{}')
      write("#{directory}/05_tables/000001.sql")
      extra_files.each { |path, content| write("#{directory}/#{path}", content) }
    end

    it 'reports a dump that is not at output_path any more' do
      write_dump('db/schema', '08_views/active.sql' => "SELECT 1;\n#{BetterStructureSql::FileWriter::GENERATED_COMMENT}")

      expect(findings.sole).to have_attributes(
        severity: :warning, message: 'db/schema is a dump that no configured database uses', fix: 'Delete it, if nothing else reads it'
      )
    end

    {
      'a hand-written file in a section' => { '05_tables/extra.custom.sql' => 'CREATE TABLE extra ();' },
      'a file next to the sections' => { 'README.md' => 'Read me' },
      'a hidden file' => { '.keep' => '' },
      'a directory of its own' => { 'seeds/000001.sql' => 'INSERT' }
    }.each do |kind, files|
      it "says nothing about a directory with #{kind}, which the gem did not write" do
        write_dump('db/schema', files)

        expect(findings).to eq([])
      end
    end

    it 'says nothing about a directory that only has a header' do
      write('db/other/_header.sql')

      expect(findings).to eq([])
    end

    it 'says that Rails does not write db/structure.sql any more, but not to delete a file it cannot recognize' do
      config.output_path = 'db/schema'
      write_dump('db/schema')
      expect(findings).to eq([])

      config.replace_default_dump = config.replace_default_load = true
      allow(ActiveRecord).to receive(:schema_format).and_return(:sql)
      expect(findings.sole).to have_attributes(
        severity: :warning, message: 'db/structure.sql is out of date: with config.replace_default_dump Rails writes db/schema',
        fix: 'Check whether something still reads it'
      )
    end

    it 'judges no other path while SCHEMA moves the schema' do
      write_dump('db/schema')
      stub_const('ENV', ENV.to_h.merge('SCHEMA' => 'db/elsewhere.sql'))

      expect(findings).to eq([])
    end

    context 'with several databases' do
      let(:animals) { {} } # further options in config/database.yml
      let(:databases) do
        ActiveRecord::DatabaseConfigurations.new(
          Rails.env => { 'primary' => { adapter: 'sqlite3', database: 'a' }, 'animals' => { adapter: 'sqlite3', database: 'b', **animals } }
        )
      end

      before do
        allow(ActiveRecord::Base).to receive(:configurations).and_return(databases)
        allow(ActiveRecord::Tasks::DatabaseTasks).to receive(:db_dir).and_return('db')
        allow(ActiveRecord).to receive(:schema_format).and_return(:sql)
        config.replace_default_dump = config.replace_default_load = true
      end

      def check(name)
        allow(connection.pool).to receive(:db_config).and_return(databases.configs_for(env_name: Rails.env, name:))
        findings
      end

      context 'when the primary dumps to a directory' do
        before do
          root.join('db/structure.sql').delete
          write_dump('db/schema')
          write('db/animals_structure.sql')
        end

        it 'leaves the schema of the primary alone when it checks the other one' do
          config.output_path = 'db/animals_structure.sql'

          expect(check('animals')).to eq([])
        end

        it 'accepts both schemas when it checks the primary' do
          config.output_path = 'db/schema'

          expect(check('primary')).to eq([])
        end
      end

      context 'when the other database dumps to a directory' do
        let(:animals) { { schema_dump: 'animals_schema' } }

        before { write_dump('db/animals_schema') }

        it 'leaves that directory alone when it checks the primary' do
          expect(check('primary')).to eq([])
        end

        it 'accepts it when it checks the other one' do
          config.output_path = 'db/animals_schema'

          expect(check('animals')).to eq([])
        end

        context 'with an environment that has only the primary' do
          let(:databases) do
            other = { 'primary' => { adapter: 'sqlite3', database: 'a' }, 'animals' => { adapter: 'sqlite3', database: 'b', **animals } }
            ActiveRecord::DatabaseConfigurations.new(Rails.env => other.slice('primary'), 'production' => other)
          end

          it 'leaves the directory alone, which production uses' do
            expect(check('primary')).to eq([])
          end
        end
      end

      context 'when the other database dumps to db/structure.sql' do
        let(:animals) { { schema_dump: 'structure.sql' } }

        it 'does not call it out of date' do
          config.output_path = 'db/schema'
          write_dump('db/schema')

          expect(check('primary')).to eq([])
        end
      end

      it 'checks what the application has once for the primary only' do
        config.enable_schema_versions = true
        routes.draw { mount BetterStructureSql::Engine => '/schema' }
        allow(connection).to receive(:table_exists?).and_call_original
        allow(connection).to receive(:table_exists?).with('better_structure_sql_schema_versions').and_return(false)
        write('db/animals_structure.sql')

        expect(check('primary').map(&:severity)).to eq(%i[error warning])
        config.output_path = 'db/animals_structure.sql'
        expect(check('animals')).to eq([])
      end

      it 'names the task of the database that has no dump' do
        config.output_path = 'db/animals_structure.sql'
        expect(check('animals').sole).to have_attributes(message: 'There is no dump at db/animals_structure.sql', fix: 'Run rails db:schema:dump:animals')

        config.replace_default_dump = config.replace_default_load = false
        expect(check('animals').sole).to have_attributes(fix: 'Run rails db:schema:dump_better:animals')
      end
    end

    it 'mentions files that a changed file_layout will rename' do
      config.output_path = 'db/schema'
      write('db/schema/_header.sql')
      write('db/schema/05_tables/000001.sql')
      write('db/schema/20_migrations/000001.sql')
      expect(findings).to eq([])

      config.file_layout = :per_object
      expect(messages(:info)).to eq(['db/schema was not written with config.file_layout = :per_object: the next dump renames its files'])

      root.join('db/schema/05_tables/000001.sql').delete
      write('db/schema/05_tables/users.sql', "#{BetterStructureSql::FileWriter::GENERATED_COMMENT}\n\nCREATE TABLE users ();\n")
      expect(findings).to eq([])

      config.file_layout = :chunked
      expect(messages(:info)).to eq(['db/schema was not written with config.file_layout = :chunked: the next dump renames its files'])
    end

    it 'ignores files the gem did not write' do
      config.output_path = 'db/schema'
      write('db/schema/_header.sql')
      write('db/schema/05_tables/by_hand.sql', 'CREATE TABLE users ();')

      expect(findings).to eq([])
    end
  end

  describe 'tasks of Rails' do
    let(:schema_format) { :sql }

    before { allow(ActiveRecord).to receive(:schema_format).and_return(schema_format) }

    it 'accepts both replaced' do
      config.replace_default_dump = config.replace_default_load = true

      expect(findings).to eq([])
    end

    it 'reports a single file that the client of the database has to load' do
      config.replace_default_dump = true

      expect(messages(:warning)).to contain_exactly(/\Aconfig.replace_default_load is off: db:schema:load needs the (psql|sqlite3) client\z/)
    end

    it 'accepts a directory, which Rails loads with SchemaLoader either way' do
      root.join('db/structure.sql').delete
      config.output_path = 'db/schema'
      write('db/schema/_header.sql')
      config.replace_default_dump = true

      expect(findings).to eq([])
    end

    it 'reports that Rails writes its own dump to output_path' do
      config.replace_default_load = true

      expect(messages(:warning)).to contain_exactly(
        %r{\Aconfig.replace_default_dump is off: db:schema:dump writes the output of (pg_dump|sqlite3) to db/structure.sql\z}
      )
    end

    it 'reports options without effect on a Ruby schema path' do
      config.output_path = 'db/schema.rb'
      write('db/schema.rb')
      config.replace_default_dump = config.replace_default_load = true

      expect(messages(:warning)).to eq(['No effect of config.replace_default_dump and config.replace_default_load: config.output_path ends in .rb'])
    end

    context 'when the database has a Ruby schema format' do
      let(:schema_format) { :ruby }

      it 'reports options without effect' do
        config.replace_default_load = true

        expect(messages(:warning)).to eq(['No effect of config.replace_default_load: the Rails schema format of this database is :ruby'])
      end
    end
  end

  it 'reports schema versions without their table' do
    config.enable_schema_versions = true
    expect(findings).to eq([])

    allow(connection).to receive(:table_exists?).and_call_original
    allow(connection).to receive(:table_exists?).with('better_structure_sql_schema_versions').and_return(false)
    expect(messages(:error)).to eq(['config.enable_schema_versions is on, but the table better_structure_sql_schema_versions does not exist'])
  end

  describe 'web UI' do
    after { BetterStructureSql::Engine.reset_authentication! }

    # The engine keeps the last routes it was mounted in: clearing them would break the specs of its pages
    def mount_engine
      routes.draw { mount BetterStructureSql::Engine => '/schema' }
    end

    it 'reports a mounted engine without access control' do
      mount_engine

      expect(messages(:warning)).to contain_exactly(/web UI is mounted without access control: .* answers 403/)
    end

    it 'draws the routes first, which Rails 8 leaves to the first request' do
      skip 'Rails 7 draws the routes on boot' unless Rails.application.respond_to?(:reload_routes_unless_loaded)

      allow(Rails.application).to receive(:reload_routes_unless_loaded) { mount_engine }

      expect(messages(:warning)).to contain_exactly(/web UI is mounted without access control/)
    end

    it 'accepts an application that does not mount it' do
      expect(findings).to eq([])
    end

    it 'accepts each way to control access' do
      mount_engine
      BetterStructureSql::Engine.authenticate_with { true }
      expect(findings).to eq([])

      BetterStructureSql::Engine.reset_authentication!
      BetterStructureSql::Engine.authentication_handled_by_routes!
      expect(findings).to eq([])

      BetterStructureSql::Engine.reset_authentication!
      stub_const('BetterStructureSql::ApplicationController', Class.new { def authenticate_access!; end })
      expect(findings).to eq([])
    end
  end
end
