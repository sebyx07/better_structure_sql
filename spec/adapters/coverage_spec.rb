# frozen_string_literal: true

require 'rails_helper'
require 'active_record/connection_adapters/sqlite3_adapter'
require_relative '../../lib/better_structure_sql/adapters/mysql_adapter'
require_relative '../../lib/better_structure_sql/adapters/sqlite_adapter'

RSpec.describe 'objects a dump leaves out' do
  let(:adapter) { BetterStructureSql::Adapters::Registry.adapter_for(connection) }

  def undumped
    adapter.fetch_undumped_objects(connection)
  end

  describe 'PostgreSQL' do
    let(:connection) { ActiveRecord::Base.connection }

    before do
      skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i)

      connection.execute('SET LOCAL client_min_messages = error')
    end

    def names_by_type
      undumped.group_by { |object| object[:type] }.transform_values { |objects| objects.pluck(:name) }
    end

    it 'is empty when the dump has everything, extensions with their own schema included' do
      connection.execute(<<~SQL)
        CREATE SCHEMA coverage_extensions;
        CREATE EXTENSION hstore SCHEMA coverage_extensions;
        CREATE TYPE coverage_mood AS ENUM ('sad', 'ok');
        CREATE TYPE coverage_range AS RANGE (subtype = float8);
        CREATE DOMAIN coverage_email AS text;
        CREATE TABLE coverage_users (id bigserial PRIMARY KEY, number int GENERATED ALWAYS AS IDENTITY, mood coverage_mood, tags coverage_extensions.hstore);
        CREATE VIEW coverage_view AS SELECT * FROM coverage_users;
        CREATE MATERIALIZED VIEW coverage_matview AS SELECT * FROM coverage_users;
        CREATE FUNCTION coverage_function() RETURNS int LANGUAGE sql AS 'SELECT 1';
        CREATE TEMPORARY TABLE coverage_temporary (id int);
      SQL

      expect(undumped).to eq([])
    end

    it 'summarises every other schema in one entry' do
      connection.execute(<<~SQL)
        CREATE SCHEMA coverage_auth;
        CREATE SCHEMA coverage_empty;
        CREATE TABLE coverage_auth.users (id bigserial PRIMARY KEY, number int GENERATED ALWAYS AS IDENTITY);
        CREATE TABLE coverage_auth.sessions (id int);
        CREATE VIEW coverage_auth.active AS SELECT * FROM coverage_auth.users;
        CREATE TYPE coverage_auth.role AS ENUM ('admin');
        CREATE FUNCTION coverage_auth.uid() RETURNS int LANGUAGE sql AS 'SELECT 1';
      SQL

      expect(undumped).to eq(
        [
          { type: 'schema', name: 'coverage_auth', reason: 'only schema public is dumped; it has 1 function, 1 sequence, 2 tables, 1 type, 1 view' },
          { type: 'schema', name: 'coverage_empty', reason: 'only schema public is dumped; it has no objects' }
        ]
      )
    end

    {
      'constraint coverage_fk on table coverage_posts' =>
        'CREATE TABLE coverage_posts (user_id int CONSTRAINT coverage_fk REFERENCES coverage_auth.users (id))',
      'default value for column id of table coverage_posts' => 'CREATE TABLE coverage_posts (id int DEFAULT coverage_auth.uid())',
      'column roles of table coverage_posts' => 'CREATE TABLE coverage_posts (roles coverage_auth.role[])',
      'view coverage_view' => 'CREATE VIEW coverage_view AS SELECT id FROM coverage_auth.users',
      'function coverage_name(coverage_auth.users)' =>
        'CREATE FUNCTION coverage_name(coverage_auth.users) RETURNS int LANGUAGE sql AS $$SELECT 1$$',
      'trigger coverage_trigger on table coverage_posts' => <<~SQL.chomp,
        CREATE TABLE coverage_posts (id int);
        CREATE TRIGGER coverage_trigger BEFORE INSERT ON coverage_posts FOR EACH ROW EXECUTE FUNCTION coverage_auth.touch()
      SQL
      'table coverage_part' => 'CREATE TABLE coverage_part PARTITION OF coverage_auth.logs DEFAULT',
      'statistics object coverage_statistics' => <<~SQL.chomp,
        CREATE TABLE coverage_posts (id int);
        CREATE STATISTICS coverage_statistics ON (coverage_auth.next(id)) FROM coverage_posts
      SQL
      'text search dictionary coverage_dictionary' => 'CREATE TEXT SEARCH DICTIONARY coverage_dictionary (TEMPLATE = coverage_auth.words)',
      'text search configuration coverage_configuration' => <<~SQL.chomp
        CREATE TEXT SEARCH CONFIGURATION coverage_configuration (COPY = simple);
        ALTER TEXT SEARCH CONFIGURATION coverage_configuration ALTER MAPPING FOR word WITH coverage_auth.simple
      SQL
    }.each do |dependent, sql|
      it "says that the dump does not load when it has the #{dependent}, which needs another schema" do
        connection.execute(<<~SQL)
          CREATE SCHEMA coverage_auth;
          CREATE TABLE coverage_auth.users (id int PRIMARY KEY);
          CREATE TABLE coverage_auth.logs (id int) PARTITION BY RANGE (id);
          CREATE TYPE coverage_auth.role AS ENUM ('admin');
          CREATE FUNCTION coverage_auth.uid() RETURNS int LANGUAGE sql AS 'SELECT 1';
          CREATE FUNCTION coverage_auth.touch() RETURNS trigger LANGUAGE plpgsql AS 'BEGIN RETURN NEW; END';
          CREATE FUNCTION coverage_auth.next(int) RETURNS int IMMUTABLE LANGUAGE sql AS 'SELECT $1 + 1';
          CREATE TEXT SEARCH TEMPLATE coverage_auth.words (LEXIZE = dsimple_lexize, INIT = dsimple_init);
          CREATE TEXT SEARCH DICTIONARY coverage_auth.simple (TEMPLATE = pg_catalog.simple);
          #{sql};
        SQL

        expect(undumped.sole[:error]).to eq("The dump does not load into an empty database: #{dependent} needs it")
      end
    end

    it 'names the objects of the dumped schema that no generator writes, and which of them the dump needs' do
      connection.execute(<<~SQL)
        CREATE FOREIGN DATA WRAPPER coverage_fdw;
        CREATE SERVER coverage_server FOREIGN DATA WRAPPER coverage_fdw OPTIONS (host 'secret-host');
        CREATE USER MAPPING FOR PUBLIC SERVER coverage_server OPTIONS (password 'secret-password');
        CREATE FOREIGN TABLE coverage_remote (id int CHECK (id > 0)) SERVER coverage_server OPTIONS (path 'secret-path');
        CREATE FOREIGN TABLE coverage_unused (id int DEFAULT 1) SERVER coverage_server;
        CREATE VIEW coverage_view AS SELECT * FROM coverage_remote;
        CREATE PUBLICATION coverage_publication;
        CREATE SUBSCRIPTION coverage_subscription CONNECTION 'password=secret-word' PUBLICATION p WITH (connect = false, slot_name = NONE);
        CREATE FUNCTION coverage_event() RETURNS event_trigger LANGUAGE plpgsql AS 'BEGIN END';
        CREATE EVENT TRIGGER coverage_event_trigger ON ddl_command_start EXECUTE FUNCTION coverage_event();
        CREATE OPERATOR === (LEFTARG = int, RIGHTARG = int, FUNCTION = int4eq);
        CREATE OPERATOR CLASS coverage_ops FOR TYPE int USING btree AS OPERATOR 1 <, FUNCTION 1 btint4cmp(int, int);
        CREATE OPERATOR FAMILY coverage_family USING hash;
        CREATE TYPE coverage_shell;
        CREATE TYPE coverage_kind AS ENUM ('a');
        CREATE CAST (coverage_kind AS int) WITH INOUT;
        CREATE CONVERSION coverage_conversion FOR 'UTF8' TO 'LATIN1' FROM utf8_to_iso8859_1;
        CREATE TEXT SEARCH PARSER coverage_parser (START = prsd_start, GETTOKEN = prsd_nexttoken, END = prsd_end, LEXTYPES = prsd_lextype);
        CREATE TEXT SEARCH TEMPLATE coverage_template (INIT = dsimple_init, LEXIZE = dsimple_lexize);
        CREATE LANGUAGE coverage_language HANDLER plpgsql_call_handler;
        CREATE TRANSFORM FOR int LANGUAGE sql (FROM SQL WITH FUNCTION prsd_lextype(internal));
        CREATE ACCESS METHOD coverage_heap TYPE TABLE HANDLER heap_tableam_handler;
      SQL

      expect(names_by_type).to match(
        'access method' => ['coverage_heap'],
        'cast' => ['(public.coverage_kind AS integer)'],
        'conversion' => ['public.coverage_conversion'],
        'event trigger' => ['coverage_event_trigger'],
        'foreign table' => ['public.coverage_remote', 'public.coverage_unused'],
        'foreign-data wrapper' => ['coverage_fdw'],
        'language' => ['coverage_language'],
        'operator' => ['public.===(integer,integer)'],
        'operator class' => ['public.coverage_ops USING btree'],
        'operator family' => ['public.coverage_family USING hash'],
        'publication' => ['coverage_publication'],
        'server' => ['coverage_server'],
        'subscription' => ['coverage_subscription'],
        'text search parser' => ['public.coverage_parser'],
        'text search template' => ['public.coverage_template'],
        'transform' => [match(/\Afor integer (on )?language sql\z/)],
        'type' => ['public.coverage_shell'],
        'user mapping' => ['public on server coverage_server']
      )
      expect(undumped.select { |object| object[:error] }.pluck(:name, :error)).to eq(
        [['public.coverage_remote', 'The dump does not load into an empty database: view coverage_view needs it']]
      )
      expect(undumped.to_s).not_to include('secret')
    end

    it 'counts grants that differ from what a new object gets, in one entry' do
      connection.execute(<<~SQL)
        CREATE TABLE coverage_users (id serial, email text);
        CREATE TABLE coverage_same (id int);
        CREATE FUNCTION coverage_function() RETURNS int LANGUAGE sql AS 'SELECT 1';
        CREATE FUNCTION coverage_same() RETURNS int LANGUAGE sql AS 'SELECT 1';
        GRANT SELECT ON coverage_users, coverage_users_id_seq TO pg_monitor;
        GRANT UPDATE (email) ON coverage_users TO pg_monitor;
        REVOKE EXECUTE ON FUNCTION coverage_function() FROM PUBLIC;
        GRANT ALL ON coverage_same TO CURRENT_USER;
        REVOKE EXECUTE ON FUNCTION coverage_same() FROM PUBLIC;
        GRANT EXECUTE ON FUNCTION coverage_same() TO PUBLIC;
        ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO pg_monitor;
      SQL

      expect(undumped).to eq([{ type: 'grants', name: 'on 1 column, 1 default privilege, 2 relations, 1 routine', reason: 'roles belong to the server' }])
    end

    it 'names database settings without their values, which can be secrets' do
      connection.execute(<<~SQL)
        DO $$ BEGIN
          EXECUTE format('ALTER DATABASE %I SET app.jwt_key = %L', current_database(), 'secret=1');
          EXECUTE format('ALTER ROLE CURRENT_USER IN DATABASE %I SET statement_timeout = %L', current_database(), '5min');
        END $$;
      SQL

      role = connection.select_value('SELECT current_user')
      expect(names_by_type).to eq('database setting' => ['app.jwt_key', "statement_timeout for role #{role}"])
      expect(undumped.to_s).not_to include('secret')
    end

    it 'names a comment on the schema' do
      connection.execute("COMMENT ON SCHEMA public IS 'Tables of the shop'")

      expect(undumped).to eq([{ type: 'comment', name: 'on schema public', reason: 'not supported' }])
    end

    # CREATE INDEX CONCURRENTLY cannot run, and so not fail, in the transaction of an example
    it 'names invalid indexes with their table, except partitioned ones, which are dumped' do
      connection.execute(<<~SQL)
        CREATE TABLE "Coverage users" (id int PRIMARY KEY, email text);
        CREATE INDEX coverage_index ON "Coverage users" (email);
        CREATE INDEX coverage_valid ON "Coverage users" (id);
        CREATE TABLE coverage_logs (id int) PARTITION BY RANGE (id);
        CREATE TABLE coverage_logs_all PARTITION OF coverage_logs DEFAULT;
        CREATE INDEX coverage_partitioned ON ONLY coverage_logs (id);
        SET LOCAL allow_system_table_mods = on;
        UPDATE pg_index SET indisvalid = false WHERE indexrelid = 'coverage_index'::regclass;
      SQL
      partitioned = connection.select_value("SELECT indisvalid FROM pg_index WHERE indexrelid = 'coverage_partitioned'::regclass")

      expect(partitioned).to be(false)
      expect(undumped).to eq(
        [
          {
            type: 'invalid index', name: 'coverage_index on "Coverage users"',
            reason: 'a failed CREATE INDEX CONCURRENTLY leaves it behind', fix: 'Rebuild it with REINDEX INDEX CONCURRENTLY, or drop it'
          }
        ]
      )
    end

    it 'names every object that is marked DEPENDS ON EXTENSION' do
      connection.execute(<<~SQL)
        CREATE EXTENSION hstore;
        CREATE TABLE coverage_users (id int);
        CREATE INDEX coverage_index ON coverage_users (id);
        CREATE FUNCTION coverage_function(int) RETURNS int LANGUAGE sql AS 'SELECT 1';
        CREATE PROCEDURE coverage_procedure() LANGUAGE sql AS 'SELECT 1';
        CREATE FUNCTION coverage_touch() RETURNS trigger LANGUAGE plpgsql AS 'BEGIN RETURN NEW; END';
        CREATE TRIGGER coverage_trigger BEFORE INSERT ON coverage_users FOR EACH ROW EXECUTE FUNCTION coverage_touch();
        CREATE MATERIALIZED VIEW coverage_matview AS SELECT id FROM coverage_users;
        CREATE SCHEMA coverage_other;
        CREATE FUNCTION coverage_other.uid() RETURNS int LANGUAGE sql AS 'SELECT 1';
        ALTER INDEX coverage_index DEPENDS ON EXTENSION hstore;
        ALTER FUNCTION coverage_function(int) DEPENDS ON EXTENSION hstore;
        ALTER PROCEDURE coverage_procedure() DEPENDS ON EXTENSION hstore;
        ALTER TRIGGER coverage_trigger ON coverage_users DEPENDS ON EXTENSION hstore;
        ALTER MATERIALIZED VIEW coverage_matview DEPENDS ON EXTENSION hstore;
        ALTER FUNCTION coverage_other.uid() DEPENDS ON EXTENSION hstore;
      SQL

      expect(names_by_type).to eq(
        'extension dependency' => [
          'of function public.coverage_function(integer) on hstore',
          'of index public.coverage_index on hstore',
          'of materialized view public.coverage_matview on hstore',
          'of procedure public.coverage_procedure() on hstore',
          'of trigger coverage_trigger on public.coverage_users on hstore'
        ],
        'schema' => ['coverage_other']
      )
      expect(undumped.first).to include(reason: 'not supported', fix: 'Run ALTER ... DEPENDS ON EXTENSION again after a dump is loaded')
    end

    it 'names the roles that policies need, except those every server has' do
      connection.execute(<<~SQL)
        CREATE ROLE coverage_role NOLOGIN;
        CREATE TABLE coverage_users (id int);
        CREATE POLICY coverage_one ON coverage_users FOR SELECT TO coverage_role, pg_monitor USING (true);
        CREATE POLICY coverage_two ON coverage_users FOR UPDATE TO coverage_role USING (true);
        CREATE POLICY coverage_all ON coverage_users FOR DELETE USING (true);
      SQL

      expect(undumped).to eq([
        { type: 'role', name: 'coverage_role', reason: 'belongs to the server; policies that name it: 2',
          fix: 'Create it on every server before a dump is loaded' }
      ])
    end

    # Neither can be created here: a tablespace needs a directory on the server, a label its provider
    it 'names the tablespaces and the security label providers in use' do
      connection.execute(<<~SQL)
        CREATE TABLE coverage_stored (id int);
        SET LOCAL allow_system_table_mods = on;
        UPDATE pg_class SET reltablespace = (SELECT oid FROM pg_tablespace WHERE spcname = 'pg_default') WHERE relname = 'coverage_stored';
        INSERT INTO pg_seclabel (objoid, classoid, objsubid, provider, label)
        VALUES ('coverage_stored'::regclass, 'pg_class'::regclass, 0, 'coverage_provider', 'secret');
      SQL

      expect(undumped).to eq(
        [
          { type: 'security label', name: 'coverage_provider', reason: 'needs a label provider loaded by the server; labels: 1' },
          { type: 'tablespace', name: 'pg_default', reason: 'belongs to the server; relations stored in it: 1' }
        ]
      )
    end

    it 'finds the same as a role without privileges' do
      connection.execute(<<~SQL)
        CREATE FOREIGN DATA WRAPPER coverage_fdw;
        CREATE SERVER coverage_server FOREIGN DATA WRAPPER coverage_fdw;
        CREATE USER MAPPING FOR PUBLIC SERVER coverage_server OPTIONS (password 'secret');
        CREATE SUBSCRIPTION coverage_subscription CONNECTION 'password=secret' PUBLICATION p WITH (connect = false, slot_name = NONE);
      SQL
      seen_by_superuser = undumped
      connection.execute('SET LOCAL ROLE pg_signal_backend')

      expect(undumped).to eq(seen_by_superuser)
    end
  end

  describe 'SQLite' do
    let(:connection) { ActiveRecord::ConnectionAdapters::SQLite3Adapter.new(adapter: 'sqlite3', database: ':memory:') }
    let(:adapter)    { BetterStructureSql::Adapters::SqliteAdapter.new(connection) }

    after { connection.disconnect! }

    it 'is empty when the dump has everything' do
      connection.raw_connection.execute_batch('CREATE TABLE plain (id INTEGER PRIMARY KEY); CREATE VIRTUAL TABLE docs USING FTS5(title);')

      expect(undumped).to eq([])
    end

    it 'names attached databases and the virtual tables whose module is not loaded' do
      # sqlite_master is written by hand: SQLite refuses to create a table with an unknown module
      connection.raw_connection.execute_batch(<<~SQL)
        ATTACH ':memory:' AS "other db";
        PRAGMA writable_schema = ON;
        INSERT INTO sqlite_master (type, name, tbl_name, rootpage, sql)
        VALUES ('table', 'a using b', 'a using b', 0, 'CREATE VIRTUAL TABLE "a using b" /* using x */ USING "Missing" (embedding float[3])');
        PRAGMA writable_schema = RESET;
      SQL

      expect(undumped).to eq(
        [
          { type: 'attached database', name: 'other db', reason: 'only the main database file is dumped' },
          {
            type: 'virtual table', name: 'a using b', reason: 'its module Missing is not loaded',
            error: 'The dump fails when it reads the table', fix: 'Load the SQLite extension that has Missing on every connection'
          }
        ]
      )
    end
  end

  # The repository's own bundle has no MySQL driver: rows as MySQL 8.4 and MariaDB 11 return them
  describe 'MySQL and MariaDB' do
    let(:connection) { instance_double(ActiveRecord::ConnectionAdapters::AbstractAdapter) }
    let(:adapter)    { BetterStructureSql::Adapters::MysqlAdapter.new(connection) }

    before { allow(connection).to receive(:quote) { |value| "'#{value.gsub("'", "\\\\'")}'" } }

    def stub_empty_database(grants: 0)
      allow(connection).to receive_messages(select_rows: [], select_values: [], select_value: grants)
      allow(connection).to receive(:select_value).with('SELECT VERSION()').and_return('8.4.3')
    end

    it 'names tables and routines of a kind no generator writes' do
      stub_empty_database
      allow(connection).to receive(:select_rows).with(/TABLE_TYPE NOT IN/).and_return([%w[TEAPOT short], %w[TEAPOT and_stout]])

      expect(undumped).to eq(
        [
          { type: 'teapot', name: 'and_stout', reason: 'not supported' },
          { type: 'teapot', name: 'short', reason: 'not supported' }
        ]
      )
    end

    it 'does not ask for the kinds a dump holds' do
      stub_empty_database

      expect(undumped).to eq([])
      expect(connection).to have_received(:select_rows).with(
        /TABLE_TYPE NOT IN \('BASE TABLE', 'SYSTEM VERSIONED', 'VIEW', 'SEQUENCE', 'TEMPORARY'\).*ROUTINE_TYPE NOT IN \('PROCEDURE', 'FUNCTION', 'PACKAGE', 'PACKAGE BODY'\)/
      )
    end

    it 'names libraries for routines in JavaScript, which a routine that uses one needs' do
      stub_empty_database
      allow(connection).to receive(:select_value).with('SELECT VERSION()').and_return('9.7.4')
      allow(connection).to receive(:select_rows).with(/FROM information_schema.LIBRARIES/).and_return([['dates', 1], ['unused', 0]])

      expect(undumped).to eq(
        [
          { type: 'library', name: 'dates', reason: 'not supported', error: 'A routine uses it, so a load stops there' },
          { type: 'library', name: 'unused', reason: 'not supported' }
        ]
      )
    end

    it 'names views that read something that was dropped, which a dump skips' do
      stub_empty_database
      allow(connection).to receive(:select_values).with(/FROM information_schema.VIEWS/).and_return(%w[broken fine])
      allow(connection).to receive(:select_rows).with(/TABLE_COMMENT/).and_return([['fine', 'VIEW', nil], ['broken', "View 'app.broken' references invalid table(s)", nil]])

      expect(undumped).to eq([{ type: 'view', name: 'broken', reason: 'reads a table, column or function that does not exist', fix: 'Repair or drop it' }])
    end

    it 'names routines whose body the account may not read, at which a dump stops' do
      stub_empty_database
      allow(connection).to receive(:select_values).with(/FROM information_schema.ROUTINES .* ROUTINE_DEFINITION IS NULL/).and_return(['total'])

      expect(undumped).to eq(
        [
          {
            type: 'routine', name: 'total', reason: 'the server hides its body from this account',
            error: 'The dump fails when it reads the routine', fix: 'Grant the account SHOW_ROUTINE on *.*, or dump with another account'
          }
        ]
      )
    end

    it 'names events that are over, which a dump skips' do
      stub_empty_database
      allow(connection).to receive(:select_values).with(/FROM information_schema.EVENTS/).and_return(['launch'])

      expect(undumped).to eq([{ type: 'finished event', name: 'launch', reason: 'the server would not create it again', fix: 'Drop it' }])
    end

    it 'names tables of another server, which a dump skips' do
      stub_empty_database
      allow(connection).to receive(:select_rows).with(/ENGINE IN \('CONNECT', 'FEDERATED', 'SPHINX', 'SPIDER'\)/).and_return([%w[orders FEDERATED], %w[users SPIDER]])

      expect(undumped).to eq(
        [
          { type: 'remote table', name: 'orders', reason: 'engine FEDERATED: options that can hold a password are not dumped' },
          { type: 'remote table', name: 'users', reason: 'engine SPIDER: options that can hold a password are not dumped' }
        ]
      )
      expect(BetterStructureSql::Doctor::INTENDED_TYPES).not_to include('remote table')
    end

    it 'counts grants on tables and columns in one entry' do
      stub_empty_database(grants: 3)

      expect(undumped).to eq([{ type: 'grants', name: 'on tables and columns: 3', reason: 'accounts belong to the server' }])
    end

    describe '#fetch_hidden_kinds' do
      def hidden_kinds(privileges, role: 'NONE', version: '8.4.3')
        allow(connection).to receive(:select_value).with('SELECT VERSION()').and_return(version)
        allow(connection).to receive(:select_rows).with('SELECT CURRENT_USER(), CURRENT_ROLE()').and_return([['app@corp@10.0.0.%', role]])
        allow(connection).to receive(:select_values).with(/GRANTEE = '\\'app@corp\\'@\\'10\.0\.0\.%\\''/).and_return(privileges)
        adapter.fetch_hidden_kinds(connection)
      end

      it 'names what an account without the privileges cannot see' do
        expect(hidden_kinds(%w[USAGE SELECT CREATE])).to eq(
          'triggers' => 'TRIGGER on the database', 'events' => 'EVENT on the database', 'stored routines' => 'SHOW_ROUTINE on *.*'
        )
      end

      it 'accepts any privilege that shows routines' do
        ['ALTER ROUTINE', 'SHOW_ROUTINE', 'SHOW CREATE ROUTINE'].each { |privilege| expect(hidden_kinds(['TRIGGER', 'EVENT', privilege])).to eq({}) }
      end

      it 'counts the right to read every table, or the table of the routines, as the right to read routines' do
        hidden_kinds([])

        expect(connection).to have_received(:select_values).with(
          /SELECT 'SHOW_ROUTINE' FROM information_schema.USER_PRIVILEGES WHERE GRANTEE = \S+ AND PRIVILEGE_TYPE = 'SELECT' UNION SELECT 'SHOW_ROUTINE' .* TABLE_NAME = 'proc'/
        )
      end

      it 'claims nothing about an account with a role, whose privileges are not listed' do
        expect(hidden_kinds([], role: '`app_role`@`%`')).to eq({})
      end

      it 'reads the missing role of MariaDB, NULL' do
        expect(hidden_kinds(%w[TRIGGER EVENT], role: nil, version: '10.11.6-MariaDB')).to eq('stored routines' => 'SELECT on mysql.proc')
      end

      it 'recommends the smaller privilege that newer versions of MariaDB have' do
        expect(hidden_kinds(%w[TRIGGER EVENT], role: nil, version: '11.3.2-MariaDB')).to eq('stored routines' => 'SHOW CREATE ROUTINE on the database')
      end
    end
  end
end
