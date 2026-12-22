# frozen_string_literal: true

require 'spec_helper'
require 'active_record/connection_adapters/sqlite3_adapter'
require_relative '../../lib/better_structure_sql/adapters/sqlite_adapter'
require_relative '../support/query_log'

RSpec.describe BetterStructureSql::Adapters::SqliteAdapter do
  let(:connection) { double('ActiveRecord::Connection') }
  let(:adapter)    { described_class.new(connection) }

  # Introspection runs against a real in-memory database: PRAGMA output
  # (ordering, hidden columns, expression index parts) is what has to be right.
  context 'with a real SQLite database' do
    let(:connection) { ActiveRecord::ConnectionAdapters::SQLite3Adapter.new(adapter: 'sqlite3', database: ':memory:') }

    after { connection.disconnect! }

    def create_schema(sql)
      connection.raw_connection.execute_batch(sql)
    end

    describe '#fetch_extensions' do
      it 'returns only persistent PRAGMAs with non-default values' do
        create_schema('PRAGMA user_version = 7;')

        expect(adapter.fetch_extensions(connection)).to eq(
          [{ name: 'user_version', value: 7, sql: 'PRAGMA user_version = 7;' }]
        )
      end

      it 'applies auto_vacuum with a VACUUM, the only way once the file has its first page' do
        create_schema('PRAGMA auto_vacuum = 1;')

        expect(adapter.fetch_extensions(connection)).to eq(
          [{ name: 'auto_vacuum', value: 1, sql: "PRAGMA auto_vacuum = 1;\nVACUUM;" }]
        )
      end

      it 'omits connection-scoped settings such as journal_mode and cache_size' do
        expect(adapter.fetch_extensions(connection)).to eq([])
      end
    end

    describe '#fetch_tables' do
      before do
        create_schema(<<~SQL)
          CREATE TABLE regions (code TEXT, country TEXT, PRIMARY KEY (country, code)) WITHOUT ROWID;
          CREATE TABLE "ledger entries" (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            label varchar(20) COLLATE NOCASE DEFAULT 'it''s, (here)',
            amount INTEGER NOT NULL,
            total INTEGER GENERATED ALWAYS AS (amount * (1 + 1)) STORED,
            shout TEXT AS (upper(label)),
            CONSTRAINT chk_amount CHECK (amount > (0 - 100)),
            CHECK (length(label) > 1)
          );
        SQL
      end

      let(:tables) { adapter.fetch_tables(connection) }
      let(:ledger) { tables.find { |table| table[:name] == 'ledger entries' } }

      it 'keeps the original CREATE TABLE statement' do
        expect(tables.find { |table| table[:name] == 'regions' }[:sql])
          .to eq('CREATE TABLE regions (code TEXT, country TEXT, PRIMARY KEY (country, code)) WITHOUT ROWID')
      end

      it "includes Rails' schema_migrations table but not SQLite's own tables" do
        connection.execute('CREATE TABLE "schema_migrations" ("version" varchar NOT NULL PRIMARY KEY)')

        expect(tables.pluck(:name)).to eq(['ledger entries', 'regions', 'schema_migrations'])
      end

      it 'returns every column of a composite primary key in key order' do
        expect(tables.find { |table| table[:name] == 'regions' }[:primary_key]).to eq(%w[country code])
      end

      it 'keeps declared column types verbatim' do
        expect(ledger[:columns].find { |column| column[:name] == 'label' }[:type]).to eq('varchar(20)')
      end

      it 'includes generated columns with their expression' do
        generated = ledger[:columns].to_h { |column| [column[:name], column[:generated]] }

        expect(generated).to eq(
          'id' => nil, 'label' => nil, 'amount' => nil,
          'total' => { expression: 'amount * (1 + 1)', kind: 'STORED' },
          'shout' => { expression: 'upper(label)', kind: 'VIRTUAL' }
        )
      end

      it 'returns named CHECK constraints with nested parentheses intact' do
        expect(ledger[:constraints]).to eq(
          [{ name: 'chk_amount', definition: 'CHECK (amount > (0 - 100))', type: :check }]
        )
      end

      it 'does not mistake comments, strings and quoted names for syntax' do
        create_schema(<<~SQL)
          CREATE TABLE [odd (name] ( -- the "id, (
            id INTEGER PRIMARY KEY, /* it's, ) */
            -- doubled
            [a, b] INTEGER AS (id /* ) */ * 2),
            note TEXT DEFAULT ', CONSTRAINT x CHECK (1)',
            CONSTRAINT `chk ``1``` /* why */ CHECK -- (
              (note <> ')')
          );
        SQL
        table = tables.find { |candidate| candidate[:name] == 'odd (name' }

        expect(table[:columns].to_h { |column| [column[:name], column[:generated]] })
          .to eq('id' => nil, 'a, b' => { expression: 'id /* ) */ * 2', kind: 'VIRTUAL' }, 'note' => nil)
        expect(table[:constraints]).to eq([{ name: 'chk `1`', definition: "CHECK (note <> ')')", type: :check }])
      end

      it "skips SQLite's own tables, not every table starting with sqlite" do
        create_schema('CREATE TABLE sqliteXfoo (a INTEGER); CREATE TABLE counted (id INTEGER PRIMARY KEY AUTOINCREMENT); ANALYZE;')

        expect(tables.pluck(:name)).to eq(['counted', 'ledger entries', 'regions', 'sqliteXfoo'])
      end

      it 'reads the main database when a temporary table has the same name' do
        create_schema('CREATE TEMPORARY TABLE regions (id INTEGER PRIMARY KEY);')

        expect(tables.find { |table| table[:name] == 'regions' }[:columns].pluck(:name)).to eq(%w[code country])
      end
    end

    context 'with virtual tables' do
      before do
        create_schema(<<~SQL)
          CREATE VIRTUAL TABLE posts_fts USING fts5(title, body UNINDEXED);
          CREATE TABLE posts_fts_notes (id INTEGER PRIMARY KEY);
          CREATE INDEX index_notes ON posts_fts_notes (id);
          CREATE INDEX index_shadow ON posts_fts_content (c0);
        SQL
      end

      it 'returns the virtual table without the shadow tables it creates' do
        tables = adapter.fetch_tables(connection)

        expect(tables.pluck(:name)).to eq(%w[posts_fts posts_fts_notes])
        expect(tables.first).to eq(
          name: 'posts_fts', schema: 'main', sql: 'CREATE VIRTUAL TABLE posts_fts USING fts5(title, body UNINDEXED)',
          columns: %w[title body].map { |name| { name:, type: '', nullable: true, default: nil, primary_key: false, generated: nil } },
          primary_key: [], constraints: []
        )
      end

      it 'leaves out the indexes of shadow tables' do
        expect(adapter.fetch_indexes(connection).pluck(:name)).to eq(['index_notes'])
      end

      it 'says what to do when SQLite is too old to tell shadow tables apart' do
        allow(adapter).to receive(:database_version).and_return('3.36.0')

        expect { adapter.fetch_tables(connection) }.to raise_error(BetterStructureSql::IntrospectionError, <<~MESSAGE.squish)
          Dumping the virtual table posts_fts needs SQLite 3.37.0 or newer, this is 3.36.0.
          Upgrade the sqlite3 gem or the SQLite library it uses.
        MESSAGE
      end
    end

    it 'runs the same number of queries for any number of objects' do
      fetch_all = lambda do
        QueryLog.record(connection) do
          %i[fetch_extensions fetch_tables fetch_indexes fetch_foreign_keys fetch_views fetch_triggers].each { |name| adapter.public_send(name, connection) }
        end.size
      end
      create = lambda do |number|
        create_schema(<<~SQL)
          CREATE TABLE t#{number} (id INTEGER PRIMARY KEY, parent_id INTEGER REFERENCES t1 (id));
          CREATE INDEX i#{number} ON t#{number} (parent_id);
          CREATE VIEW v#{number} AS SELECT * FROM t#{number};
          CREATE TRIGGER g#{number} AFTER INSERT ON t#{number} BEGIN SELECT 1; END;
        SQL
      end

      create.call(1)
      for_one = fetch_all.call
      (2..20).each(&create)

      expect(fetch_all.call).to eq(for_one)
    end

    describe '#fetch_indexes' do
      before do
        create_schema(<<~SQL)
          CREATE TABLE users (id INTEGER PRIMARY KEY, email TEXT UNIQUE, score INTEGER);
          CREATE INDEX idx_users_score ON users (score) WHERE score > 0;
          CREATE UNIQUE INDEX idx_users_lower_email ON users (lower(email), score DESC);
        SQL
      end

      it 'returns explicit indexes with their original definitions, sorted by name' do
        expect(adapter.fetch_indexes(connection)).to eq(
          [
            { table: 'users', name: 'idx_users_lower_email', columns: ['score'], unique: true, type: 'BTREE',
              definition: 'CREATE UNIQUE INDEX idx_users_lower_email ON users (lower(email), score DESC)' },
            { table: 'users', name: 'idx_users_score', columns: ['score'], unique: false, type: 'BTREE',
              definition: 'CREATE INDEX idx_users_score ON users (score) WHERE score > 0' }
          ]
        )
      end
    end

    describe '#fetch_foreign_keys' do
      before do
        create_schema(<<~SQL)
          CREATE TABLE regions (code TEXT, country TEXT, PRIMARY KEY (code, country));
          CREATE TABLE users (id INTEGER PRIMARY KEY);
          CREATE TABLE posts (
            id INTEGER PRIMARY KEY,
            user_id INTEGER REFERENCES users (id) ON DELETE CASCADE,
            region_code TEXT,
            region_country TEXT,
            FOREIGN KEY (region_code, region_country) REFERENCES regions (code, country) ON UPDATE SET NULL
          );
        SQL
      end

      it 'returns composite keys as one entry, in declaration order' do
        expect(adapter.fetch_foreign_keys(connection)).to eq(
          [
            { table: 'posts', name: 'fk_posts_users_user_id', columns: ['user_id'], foreign_table: 'users',
              foreign_columns: ['id'], on_update: 'NO ACTION', on_delete: 'CASCADE' },
            { table: 'posts', name: 'fk_posts_regions_region_code_region_country', columns: %w[region_code region_country],
              foreign_table: 'regions', foreign_columns: %w[code country], on_update: 'SET NULL', on_delete: 'NO ACTION' }
          ]
        )
      end
    end

    context 'when statements spell a table name in another case' do
      before do
        create_schema(<<~SQL)
          CREATE TABLE "Posts" (id INTEGER PRIMARY KEY, title TEXT);
          CREATE VIEW "Recent" AS SELECT * FROM POSTS;
          CREATE TABLE replies (post_id INTEGER REFERENCES POSTS (id), gone_id INTEGER REFERENCES Missing (id));
          CREATE INDEX by_title ON pOSTS (TITLE);
          CREATE TRIGGER z AFTER INSERT ON posts BEGIN SELECT 1; END;
          CREATE TRIGGER a AFTER INSERT ON POSTS BEGIN SELECT 1; END;
          CREATE TRIGGER b INSTEAD OF INSERT ON RECENT BEGIN SELECT 1; END;
        SQL
      end

      it 'names the table or view of a trigger as it was created' do
        expect(adapter.fetch_triggers(connection).map { |trigger| trigger.values_at(:table_name, :name) })
          .to eq([%w[Posts z], %w[Posts a], %w[Recent b]])
      end

      it 'names the table a foreign key refers to as it was created, a missing one as it is written' do
        expect(adapter.fetch_foreign_keys(connection).pluck(:foreign_table)).to eq(%w[Posts Missing])
      end

      it 'names the table and columns of an index as they were created' do
        expect(adapter.fetch_indexes(connection).map { |index| index.values_at(:table, :columns) }).to eq([['Posts', ['title']]])
      end
    end

    describe '#fetch_views' do
      it 'extracts the query from statements with quoted view names' do
        create_schema(<<~SQL)
          CREATE TABLE users (id INTEGER PRIMARY KEY);
          CREATE VIEW IF NOT EXISTS "active users" AS SELECT id FROM users WHERE id > 0;
        SQL

        expect(adapter.fetch_views(connection)).to eq(
          [
            { schema: 'main', name: 'active users', definition: 'SELECT id FROM users WHERE id > 0',
              sql: 'CREATE VIEW "active users" AS SELECT id FROM users WHERE id > 0', updatable: false }
          ]
        )
      end

      it 'extracts the query after a column list and comments' do
        create_schema(<<~SQL)
          CREATE VIEW totals (a, "b AS c") /* AS (x */ AS -- both
            SELECT 1 AS one, 2;
        SQL

        expect(adapter.fetch_views(connection).pluck(:definition)).to eq(["-- both\n  SELECT 1 AS one, 2"])
      end

      it 'puts the ";" of the dump on a new line after a line comment' do
        connection.raw_connection.execute('CREATE VIEW one AS SELECT 1 -- just one')

        expect(adapter.fetch_views(connection).pluck(:sql)).to eq(["CREATE VIEW one AS SELECT 1 -- just one\n"])
      end
    end

    describe '#fetch_triggers' do
      it 'returns the original statement with parsed timing and event' do
        create_schema(<<~SQL)
          CREATE TABLE users (id INTEGER PRIMARY KEY);
          CREATE TRIGGER users_before_delete BEFORE DELETE ON users BEGIN SELECT 1; END;
        SQL

        expect(adapter.fetch_triggers(connection)).to eq(
          [
            { schema: 'main', name: 'users_before_delete', table_name: 'users', timing: 'BEFORE', event: 'DELETE',
              definition: 'CREATE TRIGGER users_before_delete BEFORE DELETE ON users BEGIN SELECT 1; END' }
          ]
        )
      end

      it 'reads timing and event from the syntax, not from names, comments or the body' do
        create_schema(<<~SQL)
          CREATE TABLE users (id INTEGER PRIMARY KEY, email TEXT);
          CREATE VIEW people AS SELECT * FROM users;
          CREATE TRIGGER "a after delete" /* AFTER INSERT */ UPDATE OF email ON users BEGIN DELETE FROM users WHERE id = 0; END;
          CREATE TRIGGER b instead  of insert ON people BEGIN SELECT 'AFTER DELETE'; END;
        SQL

        expect(adapter.fetch_triggers(connection).map { |trigger| trigger.values_at(:name, :timing, :event) })
          .to eq([['b', 'INSTEAD OF', 'INSERT'], ['a after delete', 'BEFORE', 'UPDATE']])
      end

      it 'sorts by table and name, but keeps the creation order of triggers that fire together' do
        create_schema(<<~SQL)
          CREATE TABLE users (id INTEGER PRIMARY KEY);
          CREATE TABLE posts (id INTEGER PRIMARY KEY);
          CREATE TRIGGER d AFTER INSERT ON users BEGIN SELECT 1; END;
          CREATE TRIGGER c AFTER DELETE ON users BEGIN SELECT 1; END;
          CREATE TRIGGER b AFTER INSERT ON users BEGIN SELECT 1; END;
          CREATE TRIGGER a AFTER DELETE ON posts BEGIN SELECT 1; END;
        SQL

        expect(adapter.fetch_triggers(connection).pluck(:name)).to eq(%w[a d c b])
      end
    end
  end

  describe '#fetch_custom_types' do
    it 'returns empty array (SQLite does not have custom types)' do
      expect(adapter.fetch_custom_types(connection)).to eq([])
    end
  end

  describe '#fetch_materialized_views' do
    it 'returns empty array (SQLite does not support materialized views)' do
      expect(adapter.fetch_materialized_views(connection)).to eq([])
    end
  end

  describe '#fetch_functions' do
    it 'returns empty array (SQLite does not support stored procedures/functions)' do
      expect(adapter.fetch_functions(connection)).to eq([])
    end
  end

  describe '#fetch_sequences' do
    it 'returns empty array (SQLite uses AUTOINCREMENT)' do
      expect(adapter.fetch_sequences(connection)).to eq([])
    end
  end

  describe 'capability methods' do
    it 'returns false for unsupported features' do
      expect(adapter.supports_extensions?).to be false
      expect(adapter.supports_materialized_views?).to be false
      expect(adapter.supports_custom_types?).to be false
      expect(adapter.supports_domains?).to be false
      expect(adapter.supports_functions?).to be false
      expect(adapter.supports_sequences?).to be false
    end

    it 'returns true for supported features' do
      expect(adapter.supports_triggers?).to be true
      expect(adapter.supports_check_constraints?).to be true
    end
  end

  describe '#database_version' do
    it 'detects SQLite version' do
      allow(connection).to receive(:select_value).and_return('3.45.1')

      expect(adapter.database_version).to eq('3.45.1')
    end
  end

  describe '#parse_version' do
    it 'parses SQLite version string' do
      expect(adapter.parse_version('3.45.1')).to eq('3.45.1')
      expect(adapter.parse_version('3.37.0')).to eq('3.37.0')
    end

    it 'returns unknown for invalid version' do
      expect(adapter.parse_version('invalid')).to eq('unknown')
    end
  end
end
