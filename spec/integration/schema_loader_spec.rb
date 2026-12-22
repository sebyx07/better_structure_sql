# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

# Real connections of their own: loads commit, and a failed load must leave the database and the session as they were
RSpec.describe BetterStructureSql::SchemaLoader do
  let(:temp_dir) { Pathname.new(Dir.mktmpdir) }
  let(:loader)   { described_class.new(BetterStructureSql::Configuration.new) }

  after { FileUtils.rm_rf(temp_dir) }

  def write(relative_path, content)
    temp_dir.join(relative_path).tap do |path|
      FileUtils.mkdir_p(path.dirname)
      File.write(path, content)
    end
  end

  def load_error(path)
    loader.load(path)
    nil
  rescue described_class::LoadError => e
    e
  end

  context 'with PostgreSQL' do
    let(:connection) { SchemaLoaderSpecRecord.connection }

    before do
      skip 'needs PostgreSQL (DATABASE_URL)' unless ActiveRecord::Base.connection.adapter_name == 'PostgreSQL'

      stub_const('SchemaLoaderSpecRecord', Class.new(ActiveRecord::Base) { self.abstract_class = true })
      @server = PG.connect(ActiveRecord::Base.connection.raw_connection.conninfo_hash.compact)
      @server.set_notice_processor { |_notice| nil }
      @database = "#{@server.db}_schema_loader"
      # On a connection of its own: DatabaseCleaner opened a transaction, where CREATE DATABASE is refused
      @server.exec("DROP DATABASE IF EXISTS #{@database}")
      @server.exec("CREATE DATABASE #{@database}")
      SchemaLoaderSpecRecord.establish_connection(ActiveRecord::Base.connection_db_config.configuration_hash.merge(url: nil, database: @database))
      allow(BetterStructureSql).to receive(:connection).and_return(connection)
    end

    after do
      next unless @server

      SchemaLoaderSpecRecord.remove_connection
      @server.exec("DROP DATABASE #{@database}")
      @server.close
    end

    def tables
      connection.select_values("SELECT relname FROM pg_class WHERE relkind = 'r' AND relnamespace = 'public'::regnamespace ORDER BY 1")
    end

    it 'names the file, the line and the statement of an error that has no position' do
      write('schema/05_tables/000001.sql', "CREATE TABLE a (id int);\n")
      write('schema/05_tables/000002.sql', "-- Tables\nCREATE TABLE b (id int);\n\nCREATE TABLE a (\n  id int\n);\n")

      error = load_error(temp_dir.join('schema'))

      expect(error.message).to include('schema/05_tables/000002.sql:4: ', 'relation "a" already exists', 'CREATE TABLE a (')
      expect(error.cause).to be_a(ActiveRecord::StatementInvalid)
      expect(error.cause.cause).to be_a(PG::DuplicateTable)
    end

    it 'names the statement of a syntax error, which PostgreSQL reports before it runs any statement' do
      file = write('structure.sql', "CREATE TABLE a (id int);\n\nCREATE TABEL b (\n  id int\n);\nCREATE TABLE c (id int);\n")

      expect(load_error(file).message).to include('structure.sql:3: ', 'syntax error at or near "TABEL"', 'CREATE TABEL b (')
    end

    it 'loads nothing when a statement fails, and leaves the connection usable' do
      write('schema/_header.sql', "SET search_path TO pg_catalog;\n")
      write('schema/05_tables/000001.sql', "CREATE TABLE public.a (id int);\n")
      write('schema/06_indexes/000001.sql', "CREATE INDEX i ON public.a (missing);\n")

      expect(load_error(temp_dir.join('schema'))).to be_present
      expect(tables).to eq([])
      expect(connection.select_value('SHOW search_path')).to eq('"$user", public')
    end

    it 'keeps the transaction of the caller usable after a failure' do
      file = write('structure.sql', "CREATE TABLE a (id int);\nBROKEN;\n")

      connection.transaction do
        connection.execute('CREATE TABLE kept (id int)')
        expect(load_error(file)).to be_present
        expect(connection.select_value('SELECT 1')).to eq(1)
      end

      expect(tables).to eq(['kept'])
    end

    it 'commits a long load in parts, so that it does not exhaust the lock table of the server' do
      stub_const("#{described_class}::STATEMENTS_PER_TRANSACTION", 2)
      file = write('structure.sql', "#{%w[a b c d].map { |name| "CREATE TABLE #{name} (id int);\n" }.join}BROKEN;\n")

      expect(load_error(file).message).to include('structure.sql:5: ')
      expect(tables).to eq(%w[a b c d])
    end

    it 'leaves a materialized view empty when its query fails on the empty tables, and says so' do
      allow(Rails).to receive(:logger).and_return(instance_double(ActiveSupport::Logger, warn: nil, debug: nil))
      file = write('structure.sql', <<~SQL)
        CREATE TABLE a (ok boolean);
        CREATE MATERIALIZED VIEW rate AS
         SELECT 100 * count(*) FILTER (WHERE ok) / count(*) AS percent FROM a;
        CREATE UNIQUE INDEX rate_index ON rate (percent);
        CREATE MATERIALIZED VIEW report AS SELECT percent FROM rate;
        CREATE MATERIALIZED VIEW filled AS SELECT count(*) AS n FROM a;
        CREATE TABLE b (id int);
      SQL

      loader.load(file)

      expect(tables).to eq(%w[a b])
      expect(connection.select_rows('SELECT matviewname, ispopulated, hasindexes FROM pg_matviews ORDER BY 1'))
        .to eq([['filled', true, false], ['rate', false, true], ['report', false, false]])
      expect(Rails.logger).to have_received(:warn).with(a_string_including('structure.sql:2: ', 'division by zero', 'CREATE MATERIALIZED VIEW rate AS'))
      expect(Rails.logger).to have_received(:warn).with(a_string_including('structure.sql:5: ', '"rate" has not been populated'))
    end

    it 'does not take a cancelled query for one that fails on empty tables' do
      file = write('structure.sql', "SET statement_timeout = '50ms';\nCREATE MATERIALIZED VIEW slow AS SELECT 1 AS n FROM pg_sleep(5);\n")

      expect(load_error(file).message).to include('structure.sql:2: ', 'statement timeout')
      expect(connection.select_values('SELECT matviewname FROM pg_matviews')).to eq([])
    end

    it 'is not bound by the statement_timeout of the application' do
      connection.execute("SET statement_timeout = '1s'")

      loader.load(write('structure.sql', "SELECT pg_sleep(1.1);\nCREATE TABLE a (id int);\n"))

      expect(tables).to eq(['a'])
      expect(connection.select_value('SHOW statement_timeout')).to eq('1s')
    end

    it 'refuses a database that has tables of the schema: they would stay as they are, with their migrations recorded as run' do
      connection.execute('CREATE TABLE users (id int); CREATE TABLE "Order" (id int); CREATE TABLE other (id int); CREATE TABLE schema_migrations (version text)')
      file = write('structure.sql', <<~SQL)
        CREATE TABLE IF NOT EXISTS "schema_migrations" ("version" text);
        CREATE TABLE IF NOT EXISTS "posts" ("id" int);
        CREATE UNLOGGED TABLE IF NOT EXISTS "users" ("id" int, "email" text);
        CREATE TABLE IF NOT EXISTS "Order" ("id" int);
        INSERT INTO "schema_migrations" ("version") VALUES ('1');
      SQL

      expect(load_error(file).message).to start_with('The database has tables of this schema already: users, Order. ')
      expect(tables).to eq(%w[Order other schema_migrations users])
      expect(connection.select_value('SELECT count(*) FROM schema_migrations')).to eq(0)
    end

    it 'finds a table that exists under every spelling PostgreSQL takes for it' do
      connection.execute('CREATE TABLE users (id int); CREATE TABLE schema_migrations (version text); CREATE SCHEMA audit; CREATE TABLE audit.log (id int)')
      connection.execute('CREATE VIEW report AS SELECT 1 AS id')
      spellings = { 'public.users' => 'public.users', '"public" . "users"' => 'public.users', 'USERS' => 'users', 'audit.log' => 'audit.log', 'report' => 'report' }

      spellings.each do |spelling, name|
        file = write('structure.sql', "create table if not exists #{spelling} (id int, email text);\nINSERT INTO schema_migrations VALUES ('1');\n")

        expect(load_error(file)&.message).to start_with("The database has tables of this schema already: #{name}. ")
      end
      expect(connection.columns('users').map(&:name)).to eq(['id'])
      expect(connection.select_value('SELECT count(*) FROM schema_migrations')).to eq(0)
    end

    it 'loads tables whose names only look like existing ones, and those Rails creates before a load' do
      connection.execute('CREATE TABLE users (id int); CREATE TABLE schema_migrations (version text); CREATE SCHEMA audit')
      file = write('structure.sql', <<~SQL)
        CREATE TABLE IF NOT EXISTS public.schema_migrations (version text);
        CREATE TABLE IF NOT EXISTS "Users" (id int);
        CREATE TABLE IF NOT EXISTS audit.users (id int);
        CREATE TEMPORARY TABLE IF NOT EXISTS users (id int);
      SQL

      loader.load(file)

      expect(tables).to eq(%w[Users schema_migrations users])
      expect(connection.data_source_exists?('audit.users')).to be(true)
    end

    it 'names the statements whose transaction fails on a deferred constraint' do
      write('schema/05_tables/000001.sql', <<~SQL)
        CREATE TABLE a (id int PRIMARY KEY);
        CREATE TABLE b (a_id int REFERENCES a DEFERRABLE INITIALLY DEFERRED);
      SQL
      write('schema/30_custom/000001.sql', "-- Rows\nINSERT INTO b VALUES (1);\n")

      error = load_error(temp_dir.join('schema'))

      expect(error.message).to match(%r{schema/05_tables/000001\.sql:1 to \S+/schema/30_custom/000001\.sql:2: the transaction of these statements failed: .*violates foreign key}m)
      expect(error.cause).to be_a(ActiveRecord::InvalidForeignKey)
      expect(tables).to eq([])
    end

    it 'runs no statement twice to find the one that fails: a sequence does not go back' do
      connection.execute('CREATE SEQUENCE s')
      file = write('structure.sql', "SELECT nextval('s');\nSELECT 1 / 0;\n")

      expect(load_error(file).message).to include('structure.sql:2: ', 'division by zero')
      expect(connection.select_value('SELECT last_value FROM s')).to eq(1)
    end

    it 'names the statement that fails after a COMMIT in the file, which PostgreSQL obeys' do
      connection.execute('SET client_min_messages = error') # there is no transaction in progress
      file = write('structure.sql', "CREATE TABLE a (id int);\nCOMMIT;\nSELECT * FROM missing;\n")

      expect(load_error(file).message).to include('structure.sql:3: ', 'relation "missing" does not exist')
      expect(tables).to eq(['a'])
    end

    it 'reads backslashes as the dump means them when the session has another setting' do
      skip 'PostgreSQL 19 has no other setting' if connection.database_version >= 190_000

      connection.execute('SET standard_conforming_strings = off; SET escape_string_warning = off')

      loader.load(write('structure.sql', "CREATE TABLE a (s text DEFAULT 'C:\\');\nCREATE TABLE b (s text DEFAULT ';');\n"))

      expect(connection.select_value('SHOW standard_conforming_strings')).to eq('off')
      connection.execute('SET standard_conforming_strings = on')
      expect(connection.select_values('SELECT pg_get_expr(adbin, adrelid) FROM pg_attrdef ORDER BY adrelid')).to eq(["'C:\\'::text", "';'::text"])
    end

    it 'reads backslashes as a file means them that turns the setting off' do
      skip 'PostgreSQL 19 has no other setting' if connection.database_version >= 190_000

      connection.execute('SET escape_string_warning = off')
      loader.load(write('structure.sql', "SET standard_conforming_strings = off;\nCREATE TABLE a (s text DEFAULT E'x' || 'a\\\\b');\nSET standard_conforming_strings = on;\n"))

      expect(connection.select_value('SELECT pg_get_expr(adbin, adrelid) FROM pg_attrdef')).to eq("('x'::text || 'a\\b'::text)")
    end

    it 'creates extensions in public when the path of the connection starts with another schema' do
      connection.execute('CREATE SCHEMA extra; SET search_path TO extra, public')
      schema = -> { connection.select_value("SELECT extnamespace::regnamespace FROM pg_extension WHERE extname = 'unaccent'") }

      loader.load(write('structure.sql', %(CREATE EXTENSION IF NOT EXISTS unaccent;\nSET search_path TO "$user", public;\n)))
      expect(schema.call).to eq('public')
      expect(connection.select_value('SHOW search_path')).to eq('extra, public')

      connection.execute('DROP EXTENSION unaccent')
      loader.load(write('structure.sql', "CREATE EXTENSION unaccent;\n"))
      expect(schema.call).to eq('extra')
    end

    it 'refuses a file that ends within a comment' do
      expect(load_error(write('structure.sql', "CREATE TABLE a (id int);\n/* cut off")).message).to include('structure.sql:2: ', 'the file ends within a comment')
      expect(tables).to eq([])
    end

    it 'creates a table that names no access method as heap, whatever the default of the session is' do
      connection.execute('CREATE ACCESS METHOD other_heap TYPE TABLE HANDLER heap_tableam_handler; SET default_table_access_method = other_heap')
      file = write('structure.sql', <<~SQL)
        CREATE TABLE a (id int);
        CREATE TABLE b (id int) USING other_heap;
        CREATE MATERIALIZED VIEW m AS SELECT id FROM a;
      SQL

      loader.load(file)

      methods = "SELECT relname, amname FROM pg_class c JOIN pg_am a ON a.oid = c.relam WHERE relnamespace = 'public'::regnamespace ORDER BY 1"
      expect(connection.select_rows(methods)).to eq([%w[a heap], %w[b other_heap], %w[m heap]])
      expect(connection.select_value('SHOW default_table_access_method')).to eq('other_heap')
    end

    it 'keeps the characters of a dump over a connection with another encoding' do
      SchemaLoaderSpecRecord.establish_connection(SchemaLoaderSpecRecord.connection_db_config.configuration_hash.merge(encoding: 'latin1'))
      connection = SchemaLoaderSpecRecord.connection
      allow(BetterStructureSql).to receive(:connection).and_return(connection)
      stub_const("#{described_class}::STATEMENTS_PER_TRANSACTION", 1)
      file = write('structure.sql', "SET client_encoding = 'UTF8';\nCREATE TABLE a (s text DEFAULT '日');\nCREATE TABLE b (s text DEFAULT 'Ã©');\n")

      loader.load(file)

      expect(connection.select_value('SHOW client_encoding')).to eq('LATIN1')
      connection.raw_connection.set_client_encoding('UTF8')
      defaults = 'SELECT pg_get_expr(adbin, adrelid) FROM pg_attrdef ORDER BY adrelid'
      expect(connection.raw_connection.exec(defaults).values.flatten).to eq(["'日'::text", "'Ã©'::text"])
    end

    it 'fails for a materialized view that cannot be created without its rows either' do
      file = write('structure.sql', "CREATE TABLE a (id int);\nCREATE MATERIALIZED VIEW m AS SELECT missing FROM a;\n")

      expect(load_error(file).message).to include('structure.sql:2: ', 'column "missing" does not exist')
      expect(tables).to eq([])
    end

    it 'restores the session settings a dump changes' do
      connection.execute("SET search_path TO public, pg_catalog; SET work_mem = '5MB'")
      settings = 'SELECT name, setting FROM pg_settings ORDER BY name'
      before = connection.select_rows(settings)
      file = write('structure.sql', <<~SQL)
        SET check_function_bodies = false;
        SET default_tablespace = '';
        SET work_mem = '7MB';
        SELECT pg_catalog.set_config('search_path', '', false);
        CREATE FUNCTION public.f() RETURNS int LANGUAGE sql AS $$ SELECT id FROM public.missing $$;
      SQL

      loader.load(file)

      expect(connection.select_rows(settings)).to eq(before)
    end

    it 'restores the settings PostgreSQL does not list: those of the application and the role' do
      connection.execute("SET app.kept = 'before'")
      hidden = <<~SQL.squish
        SELECT session_user, current_user, nullif(current_setting('app.kept', true), ''), nullif(current_setting('app.tenant', true), ''),
               nullif(current_setting('app.user.id', true), '')
      SQL
      before = connection.select_rows(hidden)
      statements = <<~SQL
        RESET "app.kept";
        SET SESSION app.tenant TO 'example';
        SELECT pg_catalog.set_config('app.user.id', '1', false);
        SET work_mem = '7MB';
        SET ROLE pg_monitor;
      SQL

      loader.load(write('structure.sql', statements))
      expect(connection.select_rows(hidden)).to eq(before)

      loader.load(write('structure.sql', "SET SESSION AUTHORIZATION pg_monitor;\nSET check_function_bodies = false;\n"))
      expect(connection.select_rows(hidden)).to eq(before)
      expect(connection.select_value('SHOW check_function_bodies')).to eq('on')
    end

    it 'gives a caller with a role of its own that role back' do
      connection.execute("SET log_min_messages = 'error'; SET ROLE pg_monitor")

      loader.load(write('structure.sql', "SET ROLE NONE;\nSET log_min_messages = 'panic';\nCREATE TABLE a (id int);\n"))

      expect(connection.select_rows("SELECT session_user <> current_user, current_user, current_setting('log_min_messages')")).to eq([[true, 'pg_monitor', 'error']])
    end

    it 'keeps every byte of a function body' do
      body = "\nBEGIN\n  -- Tables\n\n\n\n  RETURN 'a;  \n\n\n b';   \nEND;\n"
      connection.execute("CREATE FUNCTION f() RETURNS text LANGUAGE plpgsql AS $f$#{body}$f$")
      config = BetterStructureSql::Configuration.new
      config.output_path = temp_dir.join('structure.sql').to_s
      BetterStructureSql::Dumper.new(config, connection).dump(store_version: false)
      connection.execute('DROP FUNCTION f()')

      loader.load(config.output_path)

      expect(connection.select_value("SELECT prosrc FROM pg_proc WHERE proname = 'f'")).to eq(body)
    end
  end

  # BSS_MYSQL_URL=mysql2://root:root@127.0.0.1:3306, with DB_ADAPTER=mysql2 and BUNDLE_GEMFILE=gemfiles/matrix.gemfile
  context 'with MySQL' do
    let(:connection) { SchemaLoaderSpecRecord.connection }
    let(:database)   { 'bss_schema_loader_spec' }

    before do
      skip 'needs a MySQL server (BSS_MYSQL_URL)' if ENV['BSS_MYSQL_URL'].blank?

      stub_const('SchemaLoaderSpecRecord', Class.new(ActiveRecord::Base) { self.abstract_class = true })
      SchemaLoaderSpecRecord.establish_connection(ENV.fetch('BSS_MYSQL_URL'))
      connection.recreate_database(database)
      connection.execute("USE #{database}")
      allow(BetterStructureSql).to receive(:connection).and_return(connection)
    end

    after do
      next unless defined?(SchemaLoaderSpecRecord)

      SchemaLoaderSpecRecord.connection.drop_database(database)
      SchemaLoaderSpecRecord.remove_connection
    end

    def session
      connection.select_rows(<<~SQL.squish).first
        SELECT @@sql_mode, @@time_zone, @@character_set_client, @@character_set_results, @@collation_connection, @@character_set_connection
      SQL
    end

    def reconnect(encoding)
      SchemaLoaderSpecRecord.establish_connection("#{ENV.fetch('BSS_MYSQL_URL')}/#{database}?encoding=#{encoding}")
      SchemaLoaderSpecRecord.connection.tap { |connection| allow(BetterStructureSql).to receive(:connection).and_return(connection) }
    end

    it 'restores the session when a load fails between the settings of an object and their restore' do
      connection.execute("SET time_zone = '+03:00'")
      before = session
      file = write('structure.sql', <<~SQL)
        SET @saved_time_zone = @@time_zone, @saved_sql_mode = @@sql_mode, time_zone = '+05:00', sql_mode = 'ANSI_QUOTES';
        SET NAMES latin1;
        CREATE EVENT e ON SCHEDULE EVERY 1 NOPE DO SELECT 1;
        SET time_zone = @saved_time_zone, sql_mode = @saved_sql_mode;
      SQL

      expect(load_error(file).message).to include('structure.sql:3: ', 'CREATE EVENT e')
      expect(session).to eq(before)
    end

    it 'leaves a database that has tables of the schema alone, although the server keeps what comes before an error' do
      connection.execute('CREATE TABLE users (id int)')
      file = write('structure.sql', "CREATE TABLE IF NOT EXISTS `posts` (id int);\nCREATE TABLE IF NOT EXISTS `users` (id int, email text);\n")

      expect(load_error(file).message).to include('has tables of this schema already: users.')
      expect(connection.tables).to eq(['users'])
    end

    it 'restores the checks that hand-written SQL switches off' do
      file = write('structure.sql', "SET foreign_key_checks = 0, unique_checks = 0;\nBROKEN;\n")

      expect(load_error(file)).to be_present
      expect(connection.select_rows('SELECT @@foreign_key_checks, @@unique_checks')).to eq([[1, 1]])
    end

    it 'restores the variables that hand-written SQL sets, however it spells that' do
      variables = 'SELECT @@sql_safe_updates, @@sql_notes, @@max_heap_table_size, @@foreign_key_checks, @@group_concat_max_len'
      connection.execute('SET sql_safe_updates = 1, max_heap_table_size = 1048576')
      before = connection.select_rows(variables)
      file = write('structure.sql', <<~SQL)
        SET SESSION sql_safe_updates = 0, sql_notes = 0;
        SET @@SESSION.max_heap_table_size = 2097152;
        SET @@group_concat_max_len := 2048;
        /*!40014 SET @OLD_FOREIGN_KEY_CHECKS=@@FOREIGN_KEY_CHECKS, FOREIGN_KEY_CHECKS=0 */;
        BROKEN;
      SQL

      expect(load_error(file).message).to include('structure.sql:5: ')
      expect(connection.select_rows(variables)).to eq(before)
    end

    it 'names the line that sets a variable a session cannot set' do
      connection.execute('SET sql_safe_updates = 1')
      file = write('structure.sql', "SET sql_safe_updates = 0;\nSET max_allowed_packet = 1048576;\n")

      expect(load_error(file).message).to include('structure.sql:2: ', 'max_allowed_packet')
      expect(connection.select_value('SELECT @@sql_safe_updates')).to eq(1)
    end

    it 'leaves the clock of the session running when a file has set it' do
      loader.load(write('structure.sql', "SET timestamp = 1700000000;\nSET timestamp = DEFAULT;\n"))

      expect(Array.new(2) { connection.select_value('SELECT CAST(NOW(6) AS CHAR)') }.uniq.size).to eq(2)
    end

    it 'reads backslashes by the sql_mode that an earlier file sets' do
      write('schema/_header.sql', "SET sql_mode = 'NO_BACKSLASH_ESCAPES';\n")
      write('schema/05_tables/a.sql', "CREATE TABLE a (path varchar(9) DEFAULT 'C:\\');\nCREATE TABLE b (name varchar(9) DEFAULT 'x');\n")
      write('schema/05_tables/c.sql', "CREATE TABLE c (path varchar(9) DEFAULT 'D:\\');\n\nBROKEN 'x';\n")

      expect(load_error(temp_dir.join('schema')).message).to include('schema/05_tables/c.sql:3: ', "Statement: BROKEN 'x';")
      expect(connection.tables.sort).to eq(%w[a b c])
      expect(connection.columns('a').first.default).to eq('C:\\')
    end

    it 'finds a table that exists under its qualified name' do
      connection.execute('CREATE TABLE users (id int)')

      ["#{database}.users", "`#{database}`.`users`"].each do |name|
        file = write('structure.sql', "CREATE TABLE IF NOT EXISTS #{name} (id int, email text);\n")
        expect(load_error(file)&.message).to include("has tables of this schema already: #{database}.users.")
      end
    end

    it 'restores a setting that only the dump names' do
      before = connection.select_value('SELECT @@lc_time_names')
      file = write('structure.sql', "SET @saved_lc_time_names = @@lc_time_names, lc_time_names = 'de_DE';\nBROKEN;\n")

      expect(load_error(file)).to be_present
      expect(connection.select_value('SELECT @@lc_time_names')).to eq(before)
    end

    ['latin1', 'utf8mb4&collation=utf8mb4_bin'].each do |encoding|
      it "creates stored code with the server's own collation over a connection with encoding=#{encoding}, as a dump that names none means it" do
        connection = reconnect(encoding)
        before = session

        loader.load(write('structure.sql', "CREATE FUNCTION f() RETURNS int DETERMINISTIC RETURN 'a' = 'A';\n"))

        expect(session).to eq(before)
        expect(connection.select_value('SELECT f()')).to eq(1)
        connection = reconnect('utf8mb4')
        stored = connection.select_value("SELECT COLLATION_CONNECTION FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = '#{database}'")
        expect(stored).to eq(connection.select_value('SELECT @@collation_connection'))
      end
    end

    it 'keeps the characters of a dump over a connection with another encoding' do
      file = write('structure.sql', "CREATE TABLE `tä` (a varchar(9) CHARACTER SET utf8mb4 DEFAULT 'é 😀');\nCREATE VIEW v AS SELECT 'é 😀' AS x;\n")
      reconnect('latin1')

      loader.load(file)

      expect(load_error(write('broken.sql', 'CREATE TABLE `tö` (a nöpe);')).message).to include('broken.sql:1: ', 'CREATE TABLE `tö`')
      connection = reconnect('utf8mb4')
      connection.execute('INSERT INTO `tä` VALUES (DEFAULT)')
      expect(connection.select_rows('SELECT a, x FROM `tä`, v')).to eq([['é 😀', 'é 😀']])
    end

    it 'keeps a TIMESTAMP default when the dump is written and loaded in sessions of different time zones' do
      connection.execute("SET time_zone = '+00:00'")
      connection.execute("CREATE TABLE t (id int, at timestamp NOT NULL DEFAULT '2020-01-01 12:00:00')")
      config = BetterStructureSql::Configuration.new.tap { |options| options.output_path = temp_dir.join('structure.sql').to_s }
      connection.execute("SET time_zone = '+03:00'")
      BetterStructureSql::Dumper.new(config, connection).dump(store_version: false)
      connection.execute('DROP TABLE t')
      connection.execute("SET time_zone = '+05:00'")
      before = session

      loader.load(config.output_path)

      expect(session).to eq(before)
      connection.execute("SET time_zone = '+00:00'")
      connection.execute('INSERT INTO t (id) VALUES (1)')
      expect(connection.select_value('SELECT CAST(at AS CHAR) FROM t')).to eq('2020-01-01 12:00:00')
    end
  end

  # schema.rb drops the tables it creates (force: :cascade): loaded into another database, it deletes that one's data
  context 'with a Ruby schema and several databases' do
    # Not named "primary": Rails would put DATABASE_URL, the database of the suite, in its place
    let(:configs) { %w[people animals].index_with { |name| { adapter: 'sqlite3', database: temp_dir.join("#{name}.sqlite3").to_s } } }

    around do |example|
      # The suite's connection (an in-memory SQLite database, or an open transaction) would not survive a switch
      suite_config = ActiveRecord::Base.connection_db_config
      suite_configurations = ActiveRecord::Base.configurations
      suite_handler = ActiveRecord::Base.connection_handler
      ActiveRecord::Base.connection_handler = ActiveRecord::ConnectionAdapters::ConnectionHandler.new
      ActiveRecord::Base.configurations = { suite_config.env_name => configs, 'development' => configs.transform_values(&:dup) }
      ActiveRecord::Base.establish_connection(:people)
      example.run
    ensure
      ActiveRecord::Base.connection_handler.clear_all_connections!(:all)
      ActiveRecord::Base.connection_handler = suite_handler
      ActiveRecord::Base.configurations = suite_configurations
    end

    def on(name)
      ActiveRecord::Base.establish_connection(name.to_sym)
      yield ActiveRecord::Base.connection
    end

    it 'loads the connected database only, and leaves the data of the others alone' do
      configs.each_key do |name|
        on(name) { |connection| connection.execute('CREATE TABLE users (id integer)') && connection.execute('INSERT INTO users VALUES (1)') }
      end
      file = write('schema.rb', <<~RUBY)
        ActiveRecord::Schema[7.1].define(version: 1) { create_table('users', force: :cascade) { |t| t.string 'name' } }
      RUBY

      on('people') { loader.load(file) }

      expect(on('people') { |connection| connection.columns('users').map(&:name) }).to eq(%w[id name])
      expect(on('animals') { |connection| connection.select_values('SELECT id FROM users') }).to eq([1])
      expect(on('animals', &:tables)).to eq(['users'])
    end
  end

  context 'with SQLite' do
    let(:connection) { SchemaLoaderSpecRecord.connection }

    before do
      stub_const('SchemaLoaderSpecRecord', Class.new(ActiveRecord::Base) { self.abstract_class = true })
      SchemaLoaderSpecRecord.establish_connection(adapter: 'sqlite3', database: temp_dir.join('test.sqlite3').to_s)
      allow(BetterStructureSql).to receive(:connection).and_return(connection)
    end

    after { SchemaLoaderSpecRecord.remove_connection }

    def objects
      connection.select_values('SELECT name FROM sqlite_master ORDER BY name')
    end

    it 'loads statements, trigger bodies and PRAGMAs that a transaction would ignore' do
      connection.execute('PRAGMA foreign_keys = ON')
      trigger = "CREATE TRIGGER t AFTER INSERT ON a BEGIN\n  DELETE FROM a WHERE id = 1;\n\n\n  SELECT 'END;';\nEND"
      file = write('structure.sql', <<~SQL)
        -- PRAGMAs
        PRAGMA foreign_keys = OFF;
        PRAGMA user_version = 7;

        CREATE TABLE a (id integer PRIMARY KEY);
        CREATE TABLE b (a_id int REFERENCES a);
        INSERT INTO b VALUES (1); -- refused where foreign keys are enforced

        #{trigger};
      SQL

      loader.load(file)

      expect(objects).to eq(%w[a b t])
      expect(connection.select_value("SELECT sql FROM sqlite_master WHERE name = 't'")).to eq(trigger)
      expect(connection.select_value('SELECT a_id FROM b')).to eq(1)
      expect(connection.select_value('PRAGMA user_version')).to eq(7)
    end

    it 'restores the PRAGMAs of the connection, and not those of the database' do
      connection.execute('PRAGMA foreign_keys = ON')
      pragmas = %w[foreign_keys legacy_alter_table synchronous cache_size]
      read = -> { pragmas.map { |name| connection.select_value("PRAGMA #{name}") } }
      before = read.call
      sql = <<~SQL
        PRAGMA foreign_keys = OFF;
        PRAGMA synchronous = OFF;
        PRAGMA cache_size(-1234);
        PRAGMA user_version = 7;
        CREATE TABLE a (id int);
        PRAGMA legacy_alter_table = ON;
      SQL

      expect(load_error(write('broken.sql', "#{sql}BROKEN;\n"))).to be_present
      expect(read.call).to eq(before)
      expect(connection.select_value('PRAGMA user_version')).to eq(7)

      loader.load(write('structure.sql', sql))
      expect(read.call).to eq(before)
    end

    it 'finds a table that exists under every spelling SQLite takes for it' do
      connection.execute('CREATE TABLE users (id int)')

      ['"Users"', 'USERS', '[Users]', '`users`', 'main.users', '"main" . "USERS"'].each do |spelling|
        file = write('structure.sql', "CREATE TABLE IF NOT EXISTS #{spelling} (id int, email text);\n")
        expect(load_error(file)&.message).to match(/has tables of this schema already: users\. /i)
      end
      loader.load(write('structure.sql', "CREATE TEMP TABLE IF NOT EXISTS users (id int);\nCREATE TABLE IF NOT EXISTS temp.users (id int);\n"))
      expect(objects).to eq(['users'])
    end

    it 'refuses a file that ends within a comment, which SQLite would accept, and a VACUUM in a transaction' do
      expect(load_error(write('structure.sql', "CREATE TABLE a (id int);\n/* cut off")).message).to include('structure.sql:2: the file ends within a comment')

      file = write('structure.sql', "PRAGMA user_version = 7;\nPRAGMA auto_vacuum = 1;\nVACUUM;\n")
      connection.transaction { expect(load_error(file).message).to include('structure.sql:3: SQLite changes auto_vacuum outside of a transaction only') }
      expect([connection.tables, connection.select_value('PRAGMA user_version')]).to eq([[], 0])
    end

    it 'applies PRAGMA auto_vacuum to a database that has a page already, with the VACUUM after it' do
      connection.execute('PRAGMA user_version = 1')
      file = write('structure.sql', "PRAGMA foreign_keys = ON;\n\nPRAGMA auto_vacuum = 1;\nVACUUM;\n\nCREATE TABLE a (id int);\n")

      loader.load(file)

      expect(connection.select_value('PRAGMA auto_vacuum')).to eq(1)
      expect(objects).to eq(%w[a])
    end

    it 'names a failing statement with characters outside ASCII, which SQLite reports as bytes' do
      file = write('structure.sql', "CREATE TABLE `tö` (a int, );\n")

      expect(load_error(file).message).to include('structure.sql:1: ', 'syntax error', 'Statement: CREATE TABLE `tö` (a int, );')
    end

    it 'loads nothing when a statement fails, and names it' do
      write('schema/05_tables/000001.sql', "CREATE TABLE a (id int);\n")
      write('schema/06_indexes/000001.sql', "CREATE INDEX i ON a (id);\n\nCREATE INDEX j\n  ON missing (id);\n")

      error = load_error(temp_dir.join('schema'))

      expect(error.message).to include('schema/06_indexes/000001.sql:3: ', 'no such table: main.missing', 'CREATE INDEX j')
      expect(error.cause).to be_a(ActiveRecord::StatementInvalid)
      expect(objects).to eq([])
      expect(connection.transaction_open?).to be(false)
    end

    it 'undoes a failed load, and nothing else, in the transaction of the caller' do
      file = write('structure.sql', "CREATE TABLE a (id int);\nBROKEN;\n")

      connection.transaction do
        connection.execute('CREATE TABLE kept (id int)')
        expect(load_error(file)).to be_present
      end

      expect(objects).to eq(['kept'])
    end

    it 'names the statements whose transaction fails on a deferred constraint' do
      file = write('structure.sql', <<~SQL)
        PRAGMA foreign_keys = ON;
        CREATE TABLE a (id integer PRIMARY KEY);
        CREATE TABLE b (a_id int REFERENCES a DEFERRABLE INITIALLY DEFERRED);
        INSERT INTO b VALUES (1);
      SQL

      expect(load_error(file)&.message).to include('structure.sql:2 to ', 'structure.sql:4: the transaction of these statements failed: ', 'FOREIGN KEY constraint failed')
      expect(objects).to eq([])
      expect(connection.transaction_open?).to be(false)
    end
  end
end
