# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

RSpec.describe BetterStructureSql::SchemaLoader do
  let(:temp_dir)     { Pathname.new(Dir.mktmpdir) }
  let(:schema_dir)   { temp_dir.join('schema') }
  let(:executed)     { [] }
  let(:connection)   { double('connection', adapter_name:) }
  let(:adapter_name) { 'PostgreSQL' }
  let(:loader)       { described_class.new(BetterStructureSql::Configuration.new) }

  before do
    allow(BetterStructureSql).to receive(:connection).and_return(connection)
    allow(connection).to receive(:execute) { |sql| executed << sql unless sql.start_with?('SET statement_timeout = 0') }
    allow(connection).to receive(:transaction).and_yield
    allow(connection).to receive(:quote) { |value| "'#{value}'" }
    allow(connection).to receive(:select_value).with(/current_setting/).and_return('none')
    allow(connection).to receive(:select_value).with('SHOW client_encoding').and_return('UTF8')
    allow(connection).to receive_messages(select_rows: [], data_sources: [], show_variable: 0, current_database: 'other', pool: ActiveRecord::Base.connection_pool)
  end

  after { FileUtils.rm_rf(temp_dir) }

  def write(relative_path, content)
    path = schema_dir.join(relative_path)
    FileUtils.mkdir_p(path.dirname)
    File.write(path, content)
  end

  describe '#load with a directory' do
    it 'executes the header first, then the directories and their files in byte order' do
      files = %w[
        _header.sql 01_extensions/000001.sql 05_tables/000001.sql 05_tables/000002.sql 05_tables/a.sql 05_tables/~1-a.sql
        10_comments/000001.sql 11_policies/000001.sql 12_events/000001.sql 20_migrations/000001.sql
        30_custom/grants.sql 99_custom/a.sql
      ]
      files.shuffle.each { |file| write(file, file) }
      # Dir.glob sorts by default; the load order must not depend on it
      allow(Dir).to(receive(:glob).and_wrap_original { |glob, *args, **options| glob.call(*args, **options).shuffle })

      loader.load(schema_dir)

      expect(executed).to eq(files)
    end

    it 'ignores what is not a SQL file of a numbered directory' do
      write('_manifest.json', '{}')
      write('notes.sql', 'notes')
      write('drafts/000001.sql', 'draft')
      write('05_tables/README.md', 'readme')
      write('05_tables/000001.sql', 'SELECT 1;')

      loader.load(schema_dir)

      expect(executed).to eq(['SELECT 1'])
    end

    it 'raises LoadError for a directory without SQL files' do
      write('_manifest.json', '{}')

      expect { loader.load(schema_dir) }.to raise_error(described_class::LoadError, /No SQL files in .*schema/)
    end

    it 'loads without a Rails logger' do
      allow(Rails).to receive(:logger).and_return(nil)
      write('05_tables/000001.sql', 'SELECT 1;')

      expect { loader.load(schema_dir) }.not_to raise_error
    end

    context 'with MySQL' do
      let(:adapter_name)   { 'Mysql2' }
      let(:character_sets) { %w[utf8mb4 utf8mb4] }
      # Variables whose value a load has changed
      let(:session)        { {} }
      # Without the statements that set the session
      let(:loaded) { executed.drop(4) }

      before do
        adapter = double('adapter', load_sql_mode: 'STRICT_TRANS_TABLES', mariadb?: false)
        allow(BetterStructureSql::Adapters::Registry).to receive(:adapter_for).with(connection, adapter_override: :mysql).and_return(adapter)
        allow(connection).to receive(:select_rows).with(/\ASELECT @@SESSION.character_set_client/).and_return([character_sets])
        # A server that does not know restrict_fk_on_non_standard_key
        allow(connection).to receive(:select_rows).with(/\ASHOW SESSION VARIABLES/) do |sql|
          (sql.scan(/'(\w+)'/).flatten - ['restrict_fk_on_non_standard_key']).reverse.map { |name| [name, session.fetch(name, 'value')] }
        end
      end

      it 'loads under the sql_mode the dump was written for, and restores every setting it changes after a failure too' do
        write('12_events/000001.sql', <<~SQL)
          SET @saved_time_zone = @@time_zone, @saved_lc_time_names = @@lc_time_names, time_zone = '+05:00', lc_time_names = 'de_DE';
          BROKEN;
          SET time_zone = @saved_time_zone, lc_time_names = @saved_lc_time_names;
          SET @saved_restrict_fk_on_non_standard_key = @@restrict_fk_on_non_standard_key, restrict_fk_on_non_standard_key = 'OFF';
        SQL
        allow(connection).to receive(:execute) do |sql|
          executed << sql
          next unless sql == 'BROKEN'

          session.update('lc_time_names' => 'de_DE', 'sql_mode' => 'STRICT_TRANS_TABLES', 'time_zone' => '+05:00')
          raise ActiveRecord::StatementInvalid, 'syntax error'
        end
        variables = %w[character_set_client character_set_results collation_connection innodb_strict_mode lc_time_names sql_mode time_zone]

        expect { loader.load(schema_dir) }.to raise_error(described_class::LoadError, /:2: syntax error/)
        expect(executed).to eq(
          [
            "SET #{variables.map { |name| "@load_#{name} = @@SESSION.#{name}" }.join(', ')}, SESSION sql_mode = ''",
            "SET SESSION sql_mode = 'STRICT_TRANS_TABLES'",
            'SET SESSION innodb_strict_mode = OFF',
            "SET SESSION character_set_client = utf8mb4, SESSION collation_connection = COLLATION(CONVERT('' USING utf8mb4))",
            'SET @saved_time_zone = @@time_zone, @saved_lc_time_names = @@lc_time_names, ' \
            "time_zone = '+05:00', lc_time_names = 'de_DE'",
            'BROKEN',
            'SET SESSION lc_time_names = @load_lc_time_names, SESSION sql_mode = @load_sql_mode, SESSION time_zone = @load_time_zone'
          ]
        )
      end

      it 'goes by the connection, not by config.adapter, which is about the primary database' do
        loader.config.adapter = :postgresql
        write('05_tables/000001.sql', 'CREATE TABLE a (id int);')

        loader.load(schema_dir)

        expect(loaded).to eq(['CREATE TABLE a (id int)'])
      end

      it 'puts nothing back when nothing changed: a statement the server refuses would hide the error of the load' do
        write('05_tables/000001.sql', "SET max_allowed_packet = 1;\n")

        loader.load(schema_dir)

        expect(loaded).to eq(['SET max_allowed_packet = 1'])
      end

      it 'reads a file under the sql_mode and with the line numbers it has on the server' do
        write('_header.sql', "SET sql_mode = 'NO_BACKSLASH_ESCAPES';\n")
        write('03_functions/a.sql', "SET @saved_sql_mode = @@sql_mode, sql_mode = 'ANSI_QUOTES';\nCREATE VIEW v AS SELECT '\\';';\nSET sql_mode = @saved_sql_mode;\n")
        write('05_tables/a.sql', "SELECT 'C:\\';\nSELECT 'x';\n")

        loader.load(schema_dir)

        expect(loaded.drop(2)).to eq(["CREATE VIEW v AS SELECT '\\';'", 'SET sql_mode = @saved_sql_mode', "SELECT 'C:\\'", "SELECT 'x'"])
      end

      it 'compares table names as the server does' do
        allow(connection).to receive_messages(data_sources: ['Users'])
        write('05_tables/a.sql', "CREATE TABLE IF NOT EXISTS `users` (id int);\n")

        expect { loader.load(schema_dir) }.not_to raise_error
        allow(connection).to receive(:show_variable).with('lower_case_table_names').and_return(1)
        expect { loader.load(schema_dir) }.to raise_error(described_class::LoadError, /has tables of this schema already: users\./)
      end

      it 'sends UTF-8 text as it is over a utf8mb4 connection' do
        write('05_tables/000001.sql', "CREATE TABLE `ü` (id int);\n")

        loader.load(schema_dir)

        expect(loaded.map { |sql| [sql, sql.encoding] }).to eq([['CREATE TABLE `ü` (id int)', Encoding::UTF_8]])
      end

      context 'when the connection has another encoding' do
        let(:character_sets) { %w[latin1 utf8mb4] }

        it 'sends bytes, which the driver does not convert' do
          write('05_tables/000001.sql', "CREATE TABLE `ü` (id int);\n")

          loader.load(schema_dir)

          expect(loaded.map { |sql| [sql, sql.encoding] }).to eq([['CREATE TABLE `ü` (id int)'.b, Encoding::BINARY]])
        end
      end

      it 'skips the empty header instead of sending an empty query' do
        write('_header.sql', '')
        write('05_tables/000001.sql', "CREATE TABLE a (id int);\n\nCREATE TABLE b (id int);\n")

        loader.load(schema_dir)

        expect(loaded).to eq(['CREATE TABLE a (id int)', 'CREATE TABLE b (id int)'])
      end

      it 'keeps nested BEGIN ... END blocks and control flow inside one statement' do
        procedure = <<~SQL.strip
          CREATE PROCEDURE `bump`(IN account INT)
          BEGIN
            DECLARE done INT DEFAULT 0;
            inner_block: BEGIN
              UPDATE accounts SET quantity = quantity + 1 WHERE id = account;
            END inner_block;
            IF done = 0 THEN
              SELECT 1;
            END IF;
          END
        SQL
        trigger = "CREATE TRIGGER `t` BEFORE INSERT ON `accounts` FOR EACH ROW BEGIN\n  SET NEW.a = 1;\nEND"
        write('03_functions/000001.sql', "-- Functions\n\n#{procedure};\n\nCREATE FUNCTION `f`() RETURNS int RETURN 1;\n")
        write('09_triggers/000001.sql', "#{trigger};\n")

        loader.load(schema_dir)

        expect(loaded).to eq([procedure, 'CREATE FUNCTION `f`() RETURNS int RETURN 1', trigger])
      end

      it 'does not let query log tags into routine bodies, and restores them afterwards' do
        tagger = ->(sql, _connection) { "#{sql} /*application='App'*/" }
        original = ActiveRecord.query_transformers
        ActiveRecord.query_transformers = [tagger]
        allow(connection).to receive(:execute) do |sql|
          executed << ActiveRecord.query_transformers.reduce(sql) { |memo, transformer| transformer.call(memo, connection) }
        end
        write('03_functions/000001.sql', "CREATE FUNCTION `f`() RETURNS int RETURN 1;\n")

        loader.load(schema_dir)

        expect(loaded).to eq(['CREATE FUNCTION `f`() RETURNS int RETURN 1'])
        expect(ActiveRecord.query_transformers).to eq([tagger])
      ensure
        ActiveRecord.query_transformers = original
      end

      it 'names the file, the line and the statement that fails, and runs no other after it' do
        write('05_tables/000001.sql', "CREATE TABLE a (id int);\n\n-- broken\nCREATE TABLE b (\n  id nope\n);\n\nCREATE TABLE c (id int);\n")
        allow(connection).to receive(:execute) do |sql|
          executed << sql
          raise ActiveRecord::StatementInvalid, 'Mysql2::Error: You have an error' if sql.include?('nope')
        end

        expect { loader.load(schema_dir) }.to raise_error(described_class::LoadError) do |error|
          expect(error.message).to eq(
            "#{schema_dir}/05_tables/000001.sql:4: Mysql2::Error: You have an error\nStatement: CREATE TABLE b ("
          )
          expect(error.cause).to be_a(ActiveRecord::StatementInvalid)
        end
        expect(loaded.size).to eq(2)
      end
    end
  end

  describe '#load with a file' do
    it 'executes the file content' do
      file = temp_dir.join('structure.sql')
      File.write(file, "CREATE TABLE a ();\nCOMMENT ON TABLE a IS 'b' -- c")

      loader.load(file)

      expect(executed).to eq(["CREATE TABLE a ();\n;\nCOMMENT ON TABLE a IS 'b' -- c"])
    end

    it 'sends statement by statement what a rollback would not undo, so that nothing runs twice' do
      file = temp_dir.join('structure.sql')
      File.write(file, "CREATE TABLE a ();\nSELECT nextval('s');")

      loader.load(file)

      expect(executed).to eq(['CREATE TABLE a ()', "SELECT nextval('s')"])
    end

    it 'names a file of the application by its path from the root' do
      allow(Rails).to receive(:root).and_return(temp_dir)
      File.write(temp_dir.join('structure.sql'), 'BROKEN;')
      allow(connection).to receive(:execute).with(/BROKEN/).and_raise(ActiveRecord::StatementInvalid, 'syntax error')

      expect { loader.load('structure.sql') }
        .to raise_error(described_class::LoadError, "structure.sql:1: syntax error\nStatement: BROKEN;")
    end

    it 'does not retry on another connection when it loses this one' do
      file = temp_dir.join('structure.sql')
      File.write(file, 'SELECT 1;')
      allow(connection).to receive(:execute).with('SELECT 1').and_raise(ActiveRecord::ConnectionFailed, 'server closed the connection')

      expect { loader.load(file) }.to raise_error(described_class::LoadError, /structure\.sql:1: server closed the connection/) { |error|
        expect(error.cause).to be_a(ActiveRecord::ConnectionFailed)
      }
      expect(connection).to have_received(:execute).with('SELECT 1').once
    end
  end

  context 'when the application has several databases' do
    def configure(**databases)
      settings = databases.to_h { |name, database| [name.to_s, { 'adapter' => 'postgresql', 'database' => database }] }
      configurations = ActiveRecord::DatabaseConfigurations.new('test' => settings, 'production' => { 'primary' => { 'adapter' => 'postgresql', 'database' => 'live' } })
      allow(ActiveRecord::Base).to receive(:configurations).and_return(configurations)
      configurations.configs_for(env_name: 'test')
    end

    it 'names the one to drop: without a name, db:drop drops them all' do
      primary, animals = configure(primary: 'shop', animals: 'zoo')

      expect(described_class.rails_command(animals, 'db:drop', 'db:schema:load')).to eq('rails db:drop:animals db:schema:load:animals')
      expect(described_class.rails_command(primary, 'db:migrate')).to eq('rails db:migrate:primary')
      expect(described_class.rails_command(configure(primary: 'shop').first, 'db:drop', 'db:create')).to eq('rails db:drop db:create')
      # Not the database that the plain command would drop
      expect(described_class.rails_command(animals, 'db:drop')).to eq('rails db:drop:animals')
    end

    it 'names the environment when it is another one: in development, Rails loads the test database too' do
      configure(primary: 'shop')
      live = ActiveRecord::Base.configurations.configs_for(env_name: 'production').first

      expect(described_class.rails_command(live, 'db:drop', 'db:create')).to eq('RAILS_ENV=production rails db:drop db:create')
    end

    it 'does so in the message about a database that has the tables already' do
      _, animals = configure(primary: 'shop', animals: 'zoo')
      allow(connection).to receive_messages(pool: double(db_config: animals), current_database: 'zoo', select_rows: [%w[public cats]])
      allow(connection).to receive(:select_value).with('SELECT current_schema()').and_return('public')
      write('05_tables/a.sql', "CREATE TABLE IF NOT EXISTS cats (id int);\n")

      expect { loader.load(schema_dir) }.to raise_error(
        described_class::LoadError, 'The database has tables of this schema already: cats. A schema loads into an empty database, and zoo is not. ' \
                                    'To replace it: rails db:drop:animals db:create:animals db:schema:load:animals. To update it: rails db:migrate:animals'
      )

      # After USE, or over a connection of one's own, the commands would drop another database
      allow(connection).to receive(:current_database).and_return('zoo_copy')
      expect { loader.load(schema_dir) }.to raise_error(described_class::LoadError, /already: cats\. A schema loads into an empty database, and zoo_copy is not\z/)
      elsewhere = ActiveRecord::DatabaseConfigurations::HashConfig.new('test', 'animals', { adapter: 'postgresql', database: 'zoo', host: 'elsewhere' })
      allow(connection).to receive_messages(pool: double(db_config: elsewhere), current_database: 'zoo')
      expect { loader.load(schema_dir) }.to raise_error(described_class::LoadError, /and zoo is not\z/)
    end

    context 'when a file for MySQL creates a table in a second database' do
      let(:adapter_name) { 'Mysql2' }

      it 'hints at no command: it would drop the first one, which is not in the way' do
        shop = configure(shop: 'shop').first # Not "primary", which Rails takes from DATABASE_URL
        allow(connection).to receive_messages(pool: double(db_config: shop), current_database: 'shop', data_sources: ['users'], select_rows: [%w[archive users]])
        write('05_tables/a.sql', "CREATE TABLE IF NOT EXISTS archive.users (id int);\n")
        expect { loader.load(schema_dir) }.to raise_error(described_class::LoadError, /already: archive\.users\. A schema loads into an empty database\z/)

        write('05_tables/a.sql', "CREATE TABLE IF NOT EXISTS users (id int);\n")
        expect { loader.load(schema_dir) }.to raise_error(described_class::LoadError, /already: users\. .*To replace it: rails db:drop db:create db:schema:load\. To update it: rails db:migrate\z/)
      end
    end
  end

  describe '.check' do
    let(:dialects)   { %i[postgresql mysql sqlite] }
    let(:unfinished) { BetterStructureSql::FileWriter.const_get(:UNFINISHED_HEADER, false) }

    def refusal(path, dialect)
      described_class.check(path, dialect:)
      nil
    rescue described_class::LoadError => e
      e.message
    end

    before { allow(BetterStructureSql).to receive(:connection).and_raise('needs no connection') }

    it 'tells how many statements a load would read, in a file or a directory' do
      write('_header.sql', "SET a = 1;\n")
      write('05_tables/a.sql', "-- Tables\nCREATE TABLE a (id int);\n\nCREATE TABLE b (id int);\n")
      write('notes.sql', "'")

      dialects.each do |dialect|
        expect(described_class.check(schema_dir, dialect:)).to eq(3)
        expect(described_class.check(schema_dir.join('05_tables/a.sql').to_s, dialect:)).to eq(2)
        expect(described_class.check(schema_dir.join('_header.sql'), dialect:)).to eq(1)
      end
    end

    it 'refuses what a load refuses before it runs anything, with the file and the line' do
      write('_header.sql', "SET a = 1;\n")
      { "SELECT 1;\nSELECT 'cut" => ":2: the file ends within a string or name after ', it may be cut off", "SELECT 1;\n\nSELECT '\xFF';\n" => ':3: the statement is not UTF-8 text' }.each do |sql, reason|
        write('05_tables/a.sql', sql)
        write('05_tables/b.sql', "SELECT 'odd number of quotes;")

        dialects.each { |dialect| expect(refusal(schema_dir, dialect)).to eq("#{schema_dir}/05_tables/a.sql#{reason}") }
      end
      expect(refusal(temp_dir.join('missing'), :sqlite)).to include('Schema path not found')
    end

    it 'refuses the header of a dump that was interrupted, also when it is all there is' do
      write('_header.sql', unfinished)

      dialects.each do |dialect|
        expect(refusal(schema_dir, dialect)).to eq("#{schema_dir}/_header.sql:1: the file ends within a comment, it may be cut off")
        expect(refusal(schema_dir.join('_header.sql'), dialect)).to end_with('_header.sql:1: the file ends within a comment, it may be cut off')
      end
    end

    it 'goes by the dialect: a line end of old Macs ends a comment on PostgreSQL only' do
      write('05_tables/a.sql', "-- Tables\rCREATE TABLE a (id int);\r")

      expect(described_class.check(schema_dir, dialect: :postgresql)).to eq(1)
      %i[mysql sqlite].each { |dialect| expect(refusal(schema_dir, dialect)).to match(%r{05_tables/a\.sql:2: .*carriage return.*CREATE TABLE a \(id int\);}m) }
    end

    it 'refuses a table that the files create twice, which the server would skip the second time without a word' do
      write('05_tables/000001.sql', "-- Tables\nCREATE TABLE IF NOT EXISTS \"users\" (\n  \"id\" int\n);\n")
      write('05_tables/000002.sql', "CREATE TABLE IF NOT EXISTS \"posts\" (\"id\" int);\n\nCREATE TABLE IF NOT EXISTS \"users\" (\n  \"id\" int,\n  \"email\" text\n);\n")

      dialects.each do |dialect|
        expect(refusal(schema_dir, dialect)).to match(%r{\A\S+/05_tables/000002\.sql:3: the table users is created here and in \S+/05_tables/000001\.sql:2, })
      end
    end

    # A dump writes the table of a hand-written file as well, in the words of the server
    it 'compares files of one directory only' do
      write('05_tables/000001.sql', "CREATE TABLE IF NOT EXISTS audit (\n  id bigint NOT NULL,\n  PRIMARY KEY (id)\n);\n")
      write('30_custom/audit.sql', "CREATE TABLE IF NOT EXISTS audit (id bigserial PRIMARY KEY);\n")
      dialects.each { |dialect| expect(refusal(schema_dir, dialect)).to be_nil }

      write('30_custom/b.sql', "CREATE TABLE IF NOT EXISTS audit (id int);\n")
      dialects.each { |dialect| expect(refusal(schema_dir, dialect)).to match(%r{30_custom/b\.sql:1: the table audit is created here and in \S+/30_custom/audit\.sql:1, }) }
    end

    it 'takes a table for the same however it is written' do
      [
        "CREATE TABLE IF NOT EXISTS a (\n  x int\n);", 'CREATE TABLE IF NOT EXISTS a (x int /* the x */);', "create table if not exists a (x INT) -- a\n;", 'CREATE TABLE IF NOT EXISTS "a" ("x" int);'
      ].each do |other|
        write('structure.sql', "CREATE TABLE a (x int);\n#{other}\n")
        dialects.each { |dialect| expect([other, refusal(schema_dir.join('structure.sql'), dialect)]).to eq([other, nil]) }
      end
    end

    it 'leaves files alone that move or drop something: only the server knows then what a name means' do
      [
        "SET SCHEMA 'two';", "SELECT pg_catalog.set_config('search_path', 'two', false);", 'SET LOCAL search_path TO two;', 'RESET search_path;', 'DROP SCHEMA one CASCADE;', 'ALTER TABLE a SET SCHEMA two;',
        'DO $$ BEGIN DROP TABLE a; END $$;', 'CALL drop_all();', 'USE `two`;', 'RENAME TABLE a TO b;', 'ROLLBACK;'
      ].each do |between|
        write('structure.sql', "CREATE TABLE a (x int);\n#{between}\nCREATE TABLE IF NOT EXISTS a (x int, y int);\n")
        dialects.each { |dialect| expect([between, refusal(schema_dir.join('structure.sql'), dialect)]).to eq([between, nil]) }
      end
    end

    it 'takes a conditional comment for what it is: a statement of MySQL, and nothing for the others' do
      write('structure.sql', "CREATE TABLE a (x int);\n/*!40000 DROP TABLE IF EXISTS a */;\nCREATE TABLE IF NOT EXISTS a (x int, y int);\n")
      expect(dialects.select { |dialect| refusal(schema_dir.join('structure.sql'), dialect) }).to match_array(%i[postgresql sqlite])

      write('structure.sql', "CREATE TABLE a (x int);\nCREATE TABLE IF NOT EXISTS a (x int) /*!50100 PARTITION BY HASH (x) */;\n")
      expect(refusal(schema_dir.join('structure.sql'), :mysql)).to include('is created here and in')
    end

    it 'takes the same name for two tables where it is, and one where the files say so' do
      {
        "CREATE TABLE IF NOT EXISTS a (x int);\nCREATE TABLE IF NOT EXISTS a (x int);" => [], # as it is, nothing gets lost
        "CREATE TABLE a (x int);\nDROP TABLE IF EXISTS b, a;\nCREATE TABLE IF NOT EXISTS a (y int);" => [], "CREATE TABLE a (x int);\nALTER TABLE a RENAME TO b;\nCREATE TABLE IF NOT EXISTS a (y int);" => [],
        "CREATE TABLE a (x int);\nALTER TABLE a ADD y int;\nCREATE TABLE IF NOT EXISTS a (y int);" => dialects,
        "CREATE TABLE audit.a (x int);\nCREATE TABLE IF NOT EXISTS a (y int);" => [], "CREATE TEMP TABLE a (x int);\nCREATE TABLE IF NOT EXISTS a (y int);" => [],
        "CREATE TABLE a (x int);\nCREATE TABLE a (y int);" => [], # the server says so itself
        "SET search_path TO one;\nCREATE TABLE a (x int);\nSET search_path TO two;\nCREATE TABLE IF NOT EXISTS a (y int);" => [],
        'CREATE TABLE "A" (x int); CREATE TABLE IF NOT EXISTS a (y int);' => [:sqlite], 'CREATE TABLE A (x int); CREATE TABLE IF NOT EXISTS a (y int);' => %i[postgresql sqlite]
      }.each do |sql, refused|
        write('05_tables/a.sql', sql)

        expect([sql, dialects.select { |dialect| refusal(schema_dir, dialect)&.include?('is created here and in') }]).to eq([sql, refused])
      end
    end
  end

  describe '.join' do
    def statements_of(*contents)
      files = contents.each.with_index(1).to_h { |content, index| ["30_custom/#{index}.sql", content] }
      BetterStructureSql::SqlLexer.new(described_class.join(files)).statements.map { |statement| statement.text.delete_suffix(';').strip }
    end

    it 'keeps the statements of the files apart when a file does not end its last one' do
      expect(statements_of('SELECT 1', "SELECT 2 -- two;\n", "SELECT 3\n/* three; */\n", "SELECT 4;\n-- SELECT 5;\n", '-- six', '', 'SELECT 7'))
        .to eq(['SELECT 1', 'SELECT 2 -- two;', "SELECT 3\n/* three; */", 'SELECT 4', 'SELECT 7'])
    end

    it 'leaves what a dump writes as it is, in load order and without the files a load does not read' do
      files = {
        '05_tables/a.sql' => "CREATE TABLE a ();\n", '05_tables/.b.sql' => 'hidden', 'notes/c.sql' => 'no number', '05_tables/d/e.sql' => 'too deep',
        '_manifest.json' => '{}', '01_extensions/z.sql' => "CREATE EXTENSION z;\n", '_header.sql' => ''
      }

      expect(described_class.join(files)).to eq("\n\nCREATE EXTENSION z;\n\n\nCREATE TABLE a ();\n")
      files.each { |name, content| write(name, content) }
      expect(described_class.sql_files(schema_dir)).to eq(described_class.in_load_order(files.keys))
    end
  end

  it 'raises LoadError when the path does not exist' do
    expect { loader.load(temp_dir.join('missing')) }.to raise_error(described_class::LoadError, /not found/)
  end

  it 'raises errors that rescuing BetterStructureSql::Error catches' do
    expect(described_class::LoadError.ancestors).to include(BetterStructureSql::Error)
  end

  describe '.schema_sha1' do
    # As a file pattern, the brackets would match other names, and a checksum of nothing never changes
    it 'reads the files of a directory whose path has brackets' do
      root = temp_dir.join('app[1]{2}')
      file = root.join('05_tables', '000001.sql')
      FileUtils.mkdir_p(file.dirname)
      schemas = ['CREATE TABLE a (id int);', 'CREATE TABLE b (id int);']
      checksums = schemas.map do |sql|
        File.write(file, sql)
        described_class.schema_sha1(root)
      end

      expect(checksums).to eq(schemas.map { |sql| OpenSSL::Digest::SHA1.hexdigest(sql) })
    end
  end
end
