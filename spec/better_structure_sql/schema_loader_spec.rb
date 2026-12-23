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
    allow(connection).to receive_messages(select_rows: [], data_sources: [], show_variable: 0)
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
      let(:loaded) { executed.drop(3) }

      before do
        adapter = double('adapter', load_sql_mode: 'STRICT_TRANS_TABLES')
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
        variables = %w[character_set_client character_set_results collation_connection lc_time_names sql_mode time_zone]

        expect { loader.load(schema_dir) }.to raise_error(described_class::LoadError, /:2: syntax error/)
        expect(executed).to eq(
          [
            "SET #{variables.map { |name| "@load_#{name} = @@SESSION.#{name}" }.join(', ')}, SESSION sql_mode = ''",
            "SET SESSION sql_mode = 'STRICT_TRANS_TABLES'",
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
end
