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
      @database = "bss_schema_loader_#{SecureRandom.hex(6)}"
      # On a connection of its own: DatabaseCleaner opened a transaction, where CREATE DATABASE is refused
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

      expect(load_error(file).message).to eq(
        'The database has tables of this schema already: users, Order. ' \
        "A schema loads into an empty database, and #{connection.current_database} is not (rails db:drop:primary db:create:primary db:schema:load:primary). " \
        'To update this one, run rails db:migrate:primary'
      )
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

    it 'looks for the tables in the schema where the search_path of the file creates them, not in that of the connection' do
      connection.execute('CREATE SCHEMA tenant; CREATE TABLE public.users (old int)')
      SchemaLoaderSpecRecord.establish_connection(SchemaLoaderSpecRecord.connection_db_config.configuration_hash.merge(schema_search_path: 'tenant'))
      connection = SchemaLoaderSpecRecord.connection
      allow(BetterStructureSql).to receive(:connection).and_return(connection)
      dump = write('structure.sql', "SET search_path TO \"$user\", public;\nCREATE TABLE IF NOT EXISTS \"users\" (\"id\" int, \"n\" int);\n")

      expect(load_error(dump)&.message).to start_with('The database has tables of this schema already: public.users. ')

      connection.execute('DROP TABLE public.users; CREATE TABLE tenant.users (old int)')
      loader.load(dump)
      columns = "SELECT table_schema || '.' || column_name FROM information_schema.columns WHERE table_name = 'users' ORDER BY 1"
      expect(connection.select_values(columns)).to eq(%w[public.id public.n tenant.old])
      expect(connection.select_value('SHOW search_path')).to eq('tenant')

      # Without a path of its own the file means the one of the connection
      expect(load_error(write('own.sql', "CREATE TABLE IF NOT EXISTS users (id int);\n"))&.message).to include('already: users. ')
    end

    it 'follows every search_path a file sets, also to the schema of the user and to one it creates itself' do
      user = connection.select_value('SELECT current_user')
      connection.execute(%(CREATE SCHEMA "#{user}"; CREATE TABLE "#{user}".users (old int); CREATE SCHEMA tenant; CREATE TABLE tenant.posts (old int)))
      dump = ->(path, table) { write('structure.sql', "SET search_path TO public;\nCREATE TABLE IF NOT EXISTS a (id int);\n#{path}\nCREATE TABLE IF NOT EXISTS #{table} (id int);\n") }

      expect(load_error(dump.call('SET search_path TO "$user", public;', 'users'))&.message).to include('already: users. ') # as the connection means it
      expect(load_error(dump.call('set session search_path = tenant;', 'posts'))&.message).to include('already: tenant.posts. ')
      expect(load_error(dump.call("SELECT 1;\nSET search_path TO nope nope;", 'posts'))&.message).to include('structure.sql:4: ', 'Statement: SET search_path TO nope nope;')
      expect(tables).to eq([])

      loader.load(dump.call("CREATE SCHEMA own;\nSET search_path TO own;", 'posts'))
      expect(connection.select_value("SELECT to_regclass('own.posts')")).to eq('own.posts')
    end

    it 'finds whatever else has the name of a table: the server would skip the table' do
      connection.execute('CREATE SEQUENCE users; CREATE TYPE posts AS (id int)')

      expect(load_error(write('structure.sql', "CREATE TABLE IF NOT EXISTS users (id int);\nCREATE TABLE IF NOT EXISTS posts (id int);\n"))&.message).to include('already: users, posts. ')
    end

    it 'leaves a file alone that makes room for its tables itself, by name' do
      connection.execute('CREATE SEQUENCE a; CREATE TABLE b (old int); CREATE TABLE c (old int)')

      loader.load(write('structure.sql', "DROP SEQUENCE a;\nCREATE TABLE IF NOT EXISTS a (x int);\nALTER TABLE b RENAME TO old_b;\nCREATE TABLE IF NOT EXISTS b (x int);\n"))
      expect(tables).to eq(%w[a b c old_b])

      expect(load_error(write('structure.sql', "DROP TABLE IF EXISTS d;\nCREATE TABLE IF NOT EXISTS c (x int);\n"))&.message).to include('already: c. ')
      loader.load(write('structure.sql', "DROP TABLE IF EXISTS d,public.c, old_b CASCADE;\nCREATE TABLE IF NOT EXISTS public.c (x int);\nCREATE TABLE IF NOT EXISTS public.c (x int);\n"))
      expect(connection.select_value("SELECT attname FROM pg_attribute WHERE attrelid = 'c'::regclass AND attnum = 1")).to eq('x')
    end

    # The server skips the table without an error, and the migrations of the file are recorded as run
    it 'takes nothing else for a statement that makes room, whatever words it has' do
      connection.execute('CREATE TABLE users (id int); CREATE SCHEMA tenant')
      names = %w[users public.users]

      ['DROP TABLE IF EXISTS public.legacy;', 'SELECT count(*) FROM users;', 'DO $$ BEGIN PERFORM count(*) FROM users; END $$;', 'ALTER TABLE users ADD x int;'].each do |before|
        names.each do |name|
          file = write('structure.sql', "#{before}\nCREATE TABLE IF NOT EXISTS #{name} (id int, email varchar(9));\n")
          expect([before, name, load_error(file)&.message]).to match([before, name, /already: (?:public\.)?users\. /])
        end
      end
    end

    it 'lets the server say when a statement that names the table made no room for it' do
      connection.execute('CREATE TABLE users (id int); CREATE SCHEMA tenant')

      [
        'DROP TABLE IF EXISTS tenant.users;', 'DROP SCHEMA IF EXISTS users;', 'CREATE TABLE a (id int); ALTER TABLE a RENAME COLUMN id TO users;', 'CREATE TEMPORARY TABLE users (z int); DROP TABLE users;',
        'ALTER TABLE users RENAME TO users_old; ALTER TABLE users_old RENAME TO users;', "ALTER TABLE users ADD note varchar(30) DEFAULT 'rename to x';", "SET SCHEMA 'tenant'; DROP TABLE IF EXISTS users; SET SCHEMA 'public';",
        'START TRANSACTION; DROP TABLE users; ROLLBACK;'
      ].each do |before|
        file = write('structure.sql', "#{before}\nCREATE TABLE IF NOT EXISTS users (id int, email varchar(9));\nCREATE TABLE IF NOT EXISTS users (id int);\n")
        expect([before, load_error(file)&.message]).to match([before, /structure\.sql:2: .*relation "users" already exists/m])
      end

      connection.execute('DROP TABLE users; CREATE SEQUENCE users')
      loader.load(write('structure.sql', "DROP SEQUENCE public.users;\nCREATE TABLE IF NOT EXISTS users (id int);\n"))
      expect(tables).to include('users')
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

    it 'refuses a file that ends within a comment or a string' do
      { '/* cut off' => 'a comment', "COMMENT ON TABLE a IS 'cut" => "a string or name after '", 'DO $x$ BEGIN' => 'a string or name after $x$' }.each do |statement, inside|
        message = load_error(write('structure.sql', "CREATE TABLE a (id int);\n#{statement}")).message

        expect(message).to end_with("structure.sql:2: the file ends within #{inside}, it may be cut off")
      end
      expect(tables).to eq([])
    end

    it 'refuses COPY FROM stdin: the server waits for rows, and the end of the transaction then undoes it without an error' do
      ["\n", "1\n2\n\\.\n\nCREATE TABLE b (id int);\n", "it's; \\N\n\\.\n"].each do |rows|
        file = write('structure.sql', "CREATE TABLE a (id int);\nCOPY public.a (id)\n FROM stdin;\n#{rows}")

        expect(load_error(file)&.message).to include('structure.sql:2: COPY ... FROM stdin reads rows that only psql can send')
      end
      expect(tables).to eq([])
      loader.load(write('structure.sql', "CREATE TABLE a (id int);\nCOMMENT ON TABLE a IS 'COPY a FROM stdin';\n"))
      expect(tables).to eq(['a'])
    end

    it 'loads what a dump of pg_dump, an editor on Windows and one on an old Mac write' do
      loader.load(write('structure.sql', <<~SQL))
        \uFEFF--
        -- PostgreSQL database dump
        --

        \\restrict aCuuczCuVz2exB1zpeeJpJ9C

        CREATE TABLE a (id int);\r
        -- one\rCREATE TABLE b (id int);\r-- two\rCREATE TABLE c (id int);\r

        \\unrestrict aCuuczCuVz2exB1zpeeJpJ9C
      SQL

      expect(tables).to eq(%w[a b c])
    end

    it 'names the line of a statement that is no UTF-8 text or has a NUL character' do
      reasons = { "\xE9" => 'is not UTF-8 text', "\0" => 'has a NUL character, and the server would read only what stands before it' }
      reasons.each do |character, reason|
        file = write('structure.sql', "-- \xE9\nCREATE TABLE a (id int);\n\nCREATE TABLE b (id int DEFAULT '#{character}');\n")

        expect(load_error(file).message).to end_with("structure.sql:4: the statement #{reason}")
      end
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
    let(:database)   { "bss_schema_loader_#{SecureRandom.hex(6)}" }

    before do
      skip 'needs a MySQL server (BSS_MYSQL_URL)' if ENV['BSS_MYSQL_URL'].blank?

      stub_const('SchemaLoaderSpecRecord', Class.new(ActiveRecord::Base) { self.abstract_class = true })
      SchemaLoaderSpecRecord.establish_connection(ENV.fetch('BSS_MYSQL_URL'))
      connection.create_database(database)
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
      connection.execute('CREATE TABLE ar_internal_metadata (id int)')
      connection.execute('CREATE TABLE users (id int)')
      file = write('structure.sql', %w[ar_internal_metadata posts users].map { |name| "CREATE TABLE IF NOT EXISTS `#{name}` (id int, email text);\n" }.join)

      expect(load_error(file).message).to include('has tables of this schema already: users.')
      expect(connection.tables.sort).to eq(%w[ar_internal_metadata users])
    end

    it 'refuses a file with the line ends of old Macs, which a comment hides up to the next line feed' do
      file = write('structure.sql', "-- Tables\rCREATE TABLE a (id int);\r")

      expect(load_error(file)&.message).to match(/structure\.sql:2: .*carriage return.*CREATE TABLE a/m)
      expect(connection.tables).to eq([])
    end

    it 'restores the checks that hand-written SQL switches off' do
      file = write('structure.sql', "SET foreign_key_checks = 0, unique_checks = 0;\nBROKEN;\n")

      expect(load_error(file)).to be_present
      expect(connection.select_rows('SELECT @@foreign_key_checks, @@unique_checks')).to eq([[1, 1]])
    end

    it 'puts foreign_key_checks back after a dump that switches it off, and names the keys whose table is missing' do
      allow(Rails).to receive(:logger).and_return(instance_double(ActiveSupport::Logger, warn: nil, debug: nil))
      tables = <<~SQL
        CREATE TABLE IF NOT EXISTS a (id int PRIMARY KEY, b_id int, CONSTRAINT to_b FOREIGN KEY (b_id) REFERENCES b (id));
        CREATE TABLE IF NOT EXISTS b (id int PRIMARY KEY, c_id int, CONSTRAINT to_c FOREIGN KEY (c_id) REFERENCES c (id));
      SQL
      schema = write('structure.sql', "SET @saved_foreign_key_checks = @@foreign_key_checks, foreign_key_checks = 'OFF';\n#{tables}")

      sentence = "Foreign keys refer to tables that do not exist: b.to_c to c (#{schema}:3). The server refuses rows with values in such a key"

      # Whoever runs the task has to see it: it is also what a wrong merge of two branches looks like
      expect { loader.load(schema) }.to output("#{sentence}\n").to_stderr
      expect(Rails.logger).to have_received(:warn).once.with(sentence)
      expect(connection.select_value('SELECT @@foreign_key_checks')).to eq(1)
      connection.execute('CREATE TABLE c (id int PRIMARY KEY)')
      expect { loader.load(write('none.sql', "SET foreign_key_checks = 0;\nCREATE TABLE d (id int);\n")) }.not_to output.to_stderr
      expect(Rails.logger).to have_received(:warn).once
    end

    context 'when a key does not fit the table it refers to' do
      let(:mariadb) { connection.select_value('SELECT version()').include?('MariaDB') }
      let(:child)   { 'CREATE TABLE IF NOT EXISTS a (id int, x int, KEY k (id), CONSTRAINT fk FOREIGN KEY (id) REFERENCES b (id));' }

      before { allow(Rails).to receive(:logger).and_return(instance_double(ActiveSupport::Logger, warn: nil, debug: nil)) }

      def dump(*statements)
        write('structure.sql', "SET foreign_key_checks = 0;\n#{statements.join("\n")}\n")
      end

      def load_and_clear(*statements)
        file = dump(*statements)
        output = +''
        allow($stderr).to receive(:puts) { |line| output << line }
        error = load_error(file)
        connection.execute('SET foreign_key_checks = 0')
        connection.execute('DROP TABLE IF EXISTS a, b')
        connection.execute('DROP VIEW IF EXISTS b')
        connection.execute('SET foreign_key_checks = 1')
        error ? error.message : output
      end

      it 'says so on MariaDB, which creates it when the other table comes later, and stops on MySQL, which refuses it' do
        parents = {
          'another type' => 'id bigint PRIMARY KEY', 'no index' => 'id int', 'not first in the index' => 'id int, n int, KEY k (n, id)', 'unsigned' => 'id int unsigned PRIMARY KEY', 'no column' => 'n int PRIMARY KEY'
        }
        expected = mariadb ? /\AForeign keys do not fit the table they refer to: a\.fk to b \(.*structure\.sql:2\)\. / : /structure\.sql:3: Mysql2::Error|structure\.sql:3: Trilogy/

        parents.each { |kind, columns| expect([kind, load_and_clear(child, "CREATE TABLE IF NOT EXISTS b (#{columns});")]).to match([kind, expected]) }
      end

      it 'says nothing about a key that works, whatever index it uses, and about one to itself' do
        connection.execute('SET restrict_fk_on_non_standard_key = OFF') if connection.show_variable('restrict_fk_on_non_standard_key')
        ['id int PRIMARY KEY', 'id int, UNIQUE KEY u (id)', 'id int, n int, KEY k (id, n)'].each do |columns|
          expect(load_and_clear(child, "CREATE TABLE IF NOT EXISTS b (#{columns});")).to eq('')
        end
        expect(load_and_clear('CREATE TABLE IF NOT EXISTS a (id int PRIMARY KEY, x int, KEY k (x), CONSTRAINT fk FOREIGN KEY (x) REFERENCES a (id));')).to eq('')
      end

      it 'says so when it refers to a view, or to a table of another engine that no row can refer to' do
        expect(load_and_clear(child, 'CREATE VIEW b AS SELECT 1 AS id;')).to include('do not fit the table they refer to: a.fk to b (')

        myisam = 'CREATE TABLE IF NOT EXISTS b (id int PRIMARY KEY) ENGINE=MyISAM;'
        connection.execute('SET foreign_key_checks = 0')
        [myisam, child].each { |sql| connection.execute(sql) }
        connection.execute('SET foreign_key_checks = 1')
        connection.execute('INSERT INTO b VALUES (1)')
        usable = begin
          connection.execute('INSERT INTO a VALUES (1, 1)')
          true
        rescue ActiveRecord::InvalidForeignKey
          false # up to MySQL 9.5, and MariaDB: InnoDB checks the keys
        end
        connection.execute('DROP TABLE a, b')

        expect(load_and_clear(myisam, child)).to(usable ? eq('') : include('do not fit the table they refer to: a.fk to b ('))
      end

      it 'names file, line and statement of a key the server refuses, with its own words: those of Rails name a table IF' do
        { 'id bigint PRIMARY KEY' => 'b (id)', 'id int PRIMARY KEY' => 'b (idx)' }.each do |columns, target|
          key = "CREATE TABLE IF NOT EXISTS a (id int, KEY k (id), CONSTRAINT fk FOREIGN KEY (id) REFERENCES #{target});"
          message = load_and_clear("CREATE TABLE IF NOT EXISTS b (#{columns});", key)

          expect(message).to match(/structure\.sql:3: (?:Mysql2::Error|Trilogy::\w+): .*foreign key constraint/i).and end_with("Statement: #{key}")
          expect(message).not_to match(/table `IF`|No such column/)
        end
      end
    end

    it 'leaves a table alone that the file drops or renames itself, and no other one' do
      connection.execute('CREATE TABLE a (old int)')
      ['DROP TABLE IF EXISTS `b`,`a`;', 'RENAME TABLE b TO c, a TO d;'].each do |before|
        connection.execute('CREATE TABLE b (old int)')
        loader.load(write('structure.sql', "#{before}\nCREATE TABLE IF NOT EXISTS a (x int);\n"))
        expect(connection.columns('a').map(&:name)).to eq(['x'])
      end

      ['DROP INDEX a ON b;', 'RENAME TABLE a TO old_a, b TO a;', 'CREATE TEMPORARY TABLE a (z int); DROP TABLE a;', 'DROP VIEW IF EXISTS a;'].each do |before|
        connection.execute('DROP TABLE IF EXISTS a, b, old_a')
        connection.execute('CREATE TABLE a (old int)')
        connection.execute('CREATE TABLE b (old int, KEY a (old))')
        expect([before, load_error(write('structure.sql', "#{before}\nCREATE TABLE IF NOT EXISTS a (x int, y int);\n"))&.message]).to match([before, /structure\.sql:2: .*Table 'a' already exists/m])
      end

      ["DROP TABLE IF EXISTS `#{database}`.`legacy`;", 'SELECT count(*) FROM a;', '/*!40000 ALTER TABLE a DISABLE KEYS */;'].each do |before|
        expect([before, load_error(write('structure.sql', "#{before}\nCREATE TABLE IF NOT EXISTS `#{database}`.`a` (x int, y int);\n"))&.message]).to match([before, /tables of this schema already: /])
      end
    end

    it 'names such a key also when the checks are off for the connection, and the file does not say so' do
      connection.execute('SET foreign_key_checks = 0')
      schema = write('structure.sql', "CREATE TABLE a (id int PRIMARY KEY, c_id int, CONSTRAINT to_c FOREIGN KEY (c_id) REFERENCES c (id));\n")

      expect { loader.load(schema) }.to output(/do not exist: a\.to_c to c \(/).to_stderr
    end

    it 'names the database of a missing table that belongs to another one' do
      connection.execute('CREATE TABLE c (id int PRIMARY KEY)')
      schema = write('structure.sql', <<~SQL)
        SET foreign_key_checks = 0;
        CREATE TABLE IF NOT EXISTS b (id int PRIMARY KEY, c_id int, CONSTRAINT to_c FOREIGN KEY (c_id) REFERENCES #{database}_gone.c (id));
      SQL

      expect { loader.load(schema) }.to output(/exist: b\.to_c to #{database}_gone\.c \(/).to_stderr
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

    it 'executes nothing of a file that ends within a string: the server would keep what comes before it' do
      file = write('structure.sql', "CREATE TABLE a (id int);\nCREATE TABLE b (id int) COMMENT 'cut")

      expect(load_error(file).message).to include("structure.sql:2: the file ends within a string or name after '")
      expect(connection.tables).to eq([])
    end

    it 'creates the tables that InnoDB accepts with a warning only: they were created before its strict mode, or without it' do
      before = connection.select_value('SELECT @@SESSION.innodb_strict_mode')
      columns = Array.new(33) { |number| "c#{number} char(255)" }.join(', ')
      file = write('structure.sql', "CREATE TABLE wide (#{columns}) ENGINE=InnoDB DEFAULT CHARSET=latin1 ROW_FORMAT=COMPACT;\n")

      loader.load(file)

      expect(connection.columns('wide').size).to eq(33)
      expect(connection.select_value('SELECT @@SESSION.innodb_strict_mode')).to eq(before)
    end

    it 'loads for an account that may not switch the strict mode off' do
      name = "bss_#{SecureRandom.hex(6)}"
      admin = connection
      admin.execute("CREATE USER '#{name}'@'%' IDENTIFIED BY 'secret'")
      admin.execute("GRANT ALL ON #{database}.* TO '#{name}'@'%'")
      uri = URI.parse(ENV.fetch('BSS_MYSQL_URL'))
      SchemaLoaderSpecRecord.establish_connection("#{uri.scheme}://#{name}:secret@#{uri.host}:#{uri.port}/#{database}")
      allow(BetterStructureSql).to receive(:connection).and_return(SchemaLoaderSpecRecord.connection)

      loader.load(write('structure.sql', "CREATE TABLE a (id int);\n"))

      expect(SchemaLoaderSpecRecord.connection.tables).to eq(['a'])
    ensure
      SchemaLoaderSpecRecord.establish_connection(ENV.fetch('BSS_MYSQL_URL'))
      SchemaLoaderSpecRecord.connection.execute("DROP USER '#{name}'@'%'")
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

    context 'when the dump repeats the statements of SQLite, which have no IF NOT EXISTS' do
      let(:dump) do
        write('structure.sql', <<~SQL)
          CREATE TABLE "ar_internal_metadata" ("key" varchar NOT NULL PRIMARY KEY, "value" varchar);
          CREATE TABLE "posts" ("id" integer PRIMARY KEY);
          CREATE TABLE "schema_migrations" ("version" varchar NOT NULL PRIMARY KEY);
          CREATE VIRTUAL TABLE search USING fts5(title);
          INSERT INTO "schema_migrations" (version) VALUES ('1');
        SQL
      end

      def stored
        connection.select_rows('SELECT name, sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY name').to_h
      end

      it 'names the tables that are there already, and not those of Rails, when it is loaded a second time' do
        loader.load(dump)
        before = stored

        expect(load_error(dump).message).to start_with('The database has tables of this schema already: posts, search. ')
        expect(stored).to eq(before)
      end

      it 'loads into a database that has only the tables of Rails' do
        dump.readlines.grep(/\ACREATE TABLE "(?:ar_|schema_)/).each { |sql| connection.execute(sql) }
        before = stored

        loader.load(dump)

        expect(stored).to include(before)
        expect(stored.keys).to include('posts', 'search')
        expect(connection.select_values('SELECT version FROM schema_migrations')).to eq(['1'])
      end

      it 'leaves a file alone that replaces a table itself' do
        connection.execute('CREATE TABLE posts (id int)')

        loader.load(write('structure.sql', "DROP TABLE IF EXISTS posts;\nCREATE TABLE posts (id int, title text);\n"))
        loader.load(write('structure.sql', "ALTER TABLE Posts RENAME TO old_posts;\nCREATE TABLE posts (id int);\n"))
        loader.load(write('structure.sql', "DROP TABLE IF EXISTS 'posts';\nCREATE TABLE posts (id int);\n"))
        loader.load(write('structure.sql', "DROP TABLE /* old */ IF EXISTS posts;\nCREATE TABLE IF NOT EXISTS posts (id int);\n"))

        expect(connection.tables.sort).to eq(%w[old_posts posts])
        expect(load_error(write('structure.sql', "DROP INDEX IF EXISTS posts;\nCREATE TABLE IF NOT EXISTS posts (id int, x int);\n"))&.message).to match(/structure\.sql:2: .*table "?posts"? already exists/m)
      end
    end

    it 'refuses a file that ends within a comment, which SQLite would accept, and a VACUUM in a transaction' do
      ['/* cut off', 'CREATE TABLE b (id int) /* cut off'].each do |statement|
        expect(load_error(write('structure.sql', "CREATE TABLE a (id int);\n#{statement}"))&.message).to include('structure.sql:2: the file ends within a comment')
      end

      file = write('structure.sql', "PRAGMA user_version = 7;\nPRAGMA auto_vacuum = 1;\nVACUUM;\n")
      connection.transaction { expect(load_error(file).message).to include('structure.sql:3: SQLite changes auto_vacuum outside of a transaction only') }
      expect([connection.tables, connection.select_value('PRAGMA user_version')]).to eq([[], 0])
    end

    it 'refuses a file with the line ends of old Macs, which a comment hides up to the next line feed' do
      {
        "-- Tables\rCREATE TABLE a (id int);\r" => '2: .*CREATE TABLE a', "CREATE TABLE a (id int);\r-- More\rCREATE TABLE b (id int);" => '3: .*CREATE TABLE b',
        "CREATE TABLE a (x int) -- first\r;\rCREATE TABLE b (x int);\r" => '1: .*CREATE TABLE a',
        "CREATE TABLE a (id int);\n/* two\nlines */\n\n-- More\rCREATE TABLE b (id int);\nCREATE TABLE c (id int);\n" => '6: .*CREATE TABLE b'
      }.each do |sql, place|
        expect(load_error(write('structure.sql', sql))&.message).to match(/structure\.sql:#{place}/m)
      end
      expect(objects).to eq([])

      loader.load(write('structure.sql', "CREATE TABLE a (id int);\rCREATE TABLE b (id int);\r-- end\r"))
      loader.load(write('structure.sql', "-- Windows\r\nCREATE TABLE c (id int);\r\n/* -- a\rb */\r\r\n-- end\r\r\n"))
      loader.load(write('structure.sql', "-- a title\rwith a stray one\nCREATE TABLE d (id text DEFAULT 'x\r;');\n"))
      expect(objects).to eq(%w[a b c d])
    end

    it 'refuses a statement with a NUL character: SQLite would execute the part before it' do
      file = write('structure.sql', "CREATE TABLE a (id int);\nCREATE TABLE b (id int)\0, c int);\n")

      expect(load_error(file)&.message).to include('structure.sql:2: the statement has a NUL character')
      expect(connection.tables).to eq([])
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
