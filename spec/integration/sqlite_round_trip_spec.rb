# frozen_string_literal: true

require 'rails_helper'

# Ground truth for the SQLite dump, the twin of postgresql_round_trip_spec.rb: load each
# fixture, dump it, load the dump into an empty database and dump again. Both dumps must be
# byte-identical and both databases must have the same sqlite_master.
#
# Runs with every DATABASE_URL: the databases are its own.
class SqliteRoundTripSourceRecord < ActiveRecord::Base
  self.abstract_class = true
end

RSpec.describe 'SQLite dump round-trip' do
  layouts = {
    'a single file' => ['structure.sql', {}],
    'chunked files' => ['schema', { file_layout: :chunked, max_lines_per_file: 20 }],
    'one file per object' => ['schema', { file_layout: :per_object }]
  }

  let(:temp_dir)  { Pathname.new(Dir.mktmpdir) }
  let(:databases) { [':memory:', ':memory:'] }
  let(:source)    { SqliteRoundTripSourceRecord.connection }
  # SQLite stores the comments with the statements that are executed without a ";"
  let(:commented_statements) do
    <<~SQL.lines(chomp: true)
      CREATE TABLE t (a INTEGER) STRICT -- table
      CREATE TABLE u (a INTEGER)
      CREATE INDEX i ON t (a) -- index;
      CREATE INDEX j ON t (a)
      CREATE VIEW v AS SELECT a FROM t -- view
      CREATE VIEW w AS SELECT a FROM t
    SQL
  end

  before do
    SqliteRoundTripSourceRecord.establish_connection(adapter: 'sqlite3', database: databases.first)
    with_target { ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: databases.last) }
  end

  after do
    SqliteRoundTripSourceRecord.remove_connection
    with_target { ActiveRecord::Base.remove_connection }
    FileUtils.rm_rf(temp_dir)
  end

  def with_target(&)
    ActiveRecord::Base.connected_to(role: :sqlite_round_trip_target, &)
  end

  def fixture(name)
    File.read(File.expand_path("../fixtures/sqlite_round_trip/#{name}.sql", __dir__))
  end

  # Dumps into a directory of its own and returns its files
  # @return [Hash<String, String>] Relative path => bytes
  def dump(connection, directory, output, options)
    config = BetterStructureSql::Configuration.new
    config.output_path = temp_dir.join(directory, output).to_s
    options.each { |option, value| config.public_send(:"#{option}=", value) }
    BetterStructureSql::Dumper.new(config, connection).dump(store_version: false)

    temp_dir.join(directory).glob('**/*').select(&:file?).to_h do |path|
      [path.relative_path_from(temp_dir.join(directory)).to_s, path.binread]
    end
  end

  # Everything a dump has to preserve: the statement of each object, what kind of table it
  # became, the settings in the database file and the applied migrations
  def fingerprint(connection)
    [
      'SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY type, name',
      "SELECT name, type, ncol, wr, strict FROM pragma_table_list WHERE schema = 'main' ORDER BY name",
      'SELECT u.user_version, a.application_id, v.auto_vacuum FROM pragma_user_version u, pragma_application_id a, pragma_auto_vacuum v'
    ].map { |sql| connection.select_rows(sql) } << migrations(connection)
  end

  def migrations(connection)
    connection.table_exists?('schema_migrations') ? connection.select_values('SELECT version FROM schema_migrations ORDER BY version') : []
  end

  # Loads the dump of the source into the target and expects it to dump the same
  def expect_round_trip(output, options)
    first_dump = dump(source, 'first', output, options)

    with_target do
      BetterStructureSql::SchemaLoader.new.load(temp_dir.join('first', output))
      target = ActiveRecord::Base.connection

      expect(dump(target, 'second', output, options)).to eq(first_dump)
      expect(fingerprint(target)).to eq(fingerprint(source))
      yield target if block_given?
    end
  end

  layouts.each do |layout, (output, options)|
    describe "with #{layout}" do
      Dir[File.expand_path('../fixtures/sqlite_round_trip/*.sql', __dir__)].each do |path|
        it "preserves #{File.basename(path, '.sql')}" do
          source.raw_connection.execute_batch(File.read(path))

          expect_round_trip(output, options)
        end
      end

      it 'fires triggers in the same order' do
        source.raw_connection.execute_batch(fixture('40_views_triggers'))
        fire = lambda do |connection|
          connection.execute("INSERT INTO posts (title) VALUES ('first')")
          connection.select_values('SELECT entry FROM audit ORDER BY id')
        end

        expect_round_trip(output, options) do |target|
          expect(fire.call(target)).to eq(fire.call(source)).and eq(['b (before)', 'n (before)', 'a', 'z', 'm'])
        end
      end

      it 'fires triggers in the same order when they spell the name of their table differently' do
        source.raw_connection.execute_batch(fixture('60_spellings'))
        fire = lambda do |connection|
          connection.execute("INSERT INTO posts (title) VALUES ('first')")
          connection.execute('DELETE FROM recent')
          connection.select_values('SELECT entry FROM audit ORDER BY id')
        end

        expect_round_trip(output, options) do |target|
          expect(fire.call(target)).to eq(fire.call(source)).and eq(%w[m1 a1 z1 a2 z2])
        end
      end

      it 'loads full-text search tables that work' do
        source.raw_connection.execute_batch(fixture('50_virtual_tables'))

        expect_round_trip(output, options) do |target|
          target.execute("INSERT INTO articles (id, title, body) VALUES (7, 'Dumping', 'virtual tables')")

          expect(target.select_values("SELECT rowid FROM article_index WHERE article_index MATCH 'dump'")).to eq([7])
        end
      end

      # Rails switches a database file to WAL as it connects, which fixes the file's auto_vacuum setting
      context 'with database files' do
        let(:databases) { [temp_dir.join('source.sqlite3').to_s, temp_dir.join('target.sqlite3').to_s] }

        it 'preserves the settings in the file' do
          source.raw_connection.execute_batch('PRAGMA auto_vacuum = 2; VACUUM; PRAGMA user_version = 3; CREATE TABLE t (a INTEGER);')

          expect_round_trip(output, options) do |target|
            expect(target.select_rows('SELECT * FROM pragma_auto_vacuum, pragma_journal_mode')).to eq([[2, 'wal']])
          end
        end
      end

      it 'ends a statement that is stored with a line comment after it' do
        commented_statements.each { |sql| source.raw_connection.execute(sql) }
        first_dump = dump(source, 'first', output, options)

        with_target do
          BetterStructureSql::SchemaLoader.new.load(temp_dir.join('first', output))
          target = ActiveRecord::Base.connection

          expect(dump(target, 'second', output, options)).to eq(first_dump)
          expect(target.select_values('SELECT name FROM sqlite_master ORDER BY name')).to eq(%w[i j t u v w])
        end
      end
    end
  end

  # A new Rails application tags its queries in development, not in test or on CI
  describe 'query log tags' do
    # @param tags [Hash, nil] Tags of every statement, as ActiveRecord::QueryLogs writes them
    def create_schema(connection, tags, format)
      logs = ActiveRecord::QueryLogs
      before = [ActiveRecord.query_transformers, logs.tags]
      ActiveRecord.query_transformers = tags ? [logs] : []
      logs.tags = [tags].compact
      write_tags_as(format)
      statements.each { |statement| statement.is_a?(Array) ? connection.public_send(*statement) : connection.execute(statement) }
    ensure
      ActiveRecord.query_transformers, logs.tags = before
      write_tags_as(:legacy)
    end

    # Rails 7.1 has the first method, and an accessor of the second name that takes a formatter
    def write_tags_as(format)
      logs = ActiveRecord::QueryLogs
      logs.respond_to?(:update_formatter) ? logs.update_formatter(format) : logs.tags_formatter = format
    end

    def tagged_objects(connection)
      connection.select_values("SELECT name FROM sqlite_master WHERE sql LIKE '%/*application%' ORDER BY name")
    end

    let(:statements) do
      [
        %i[create_table posts], %i[add_column posts title string], %i[add_column posts body text], %i[add_index posts title],
        'CREATE TABLE settings (key TEXT PRIMARY KEY) STRICT, WITHOUT ROWID', "ALTER TABLE settings ADD COLUMN value ANY /* mine */ CHECK (value <> ')')\n",
        "CREATE TABLE lines (id INTEGER)\n", "CREATE INDEX lines_id ON lines (id)\n  WHERE id > 1\n", 'CREATE TABLE copied AS SELECT 1 AS id',
        "CREATE VIEW titles AS\n  SELECT title FROM posts -- it's mine\n", 'CREATE VIEW ids AS SELECT id FROM posts /*owner:billing*/;', 'CREATE VIEW bodies AS SELECT body FROM posts',
        'CREATE TRIGGER touch AFTER INSERT ON posts BEGIN SELECT 1; END', 'CREATE VIRTUAL TABLE search USING fts5(title)'
      ]
    end

    { legacy: 'My::Blog', sqlcommenter: "it's /* my */ blog" }.each do |format, name|
      it "dumps and loads the same as without them (#{format})" do
        create_schema(source, { application: name }, format)
        with_target { create_schema(ActiveRecord::Base.connection, nil, format) }
        # Not only what the dump has to remove: that SQLite stores the tags is a fact this spec stands on
        expect(tagged_objects(source)).to eq(%w[bodies index_posts_on_title lines_id posts settings titles])
        untagged_master = with_target { fingerprint(ActiveRecord::Base.connection) }
        allow(ActiveRecord::QueryLogs).to receive(:tags).and_return([{ application: name }])

        tagged_dump = dump(source, 'first', 'structure.sql', {})
        expect(tagged_dump).to eq(with_target { dump(ActiveRecord::Base.connection, 'untagged', 'structure.sql', {}) })

        with_target do
          ActiveRecord::Base.remove_connection # Rails edge keeps the pool, and its database, of an equal configuration
          ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: ':memory:')
          BetterStructureSql::SchemaLoader.new.load(temp_dir.join('first/structure.sql'))

          expect(fingerprint(ActiveRecord::Base.connection)).to eq(untagged_master)
          expect(dump(ActiveRecord::Base.connection, 'second', 'structure.sql', {})).to eq(tagged_dump)
        end
      end
    end
  end

  it 'dumps the same text whatever the order the objects were created in' do
    statements = <<~SQL.lines(chomp: true)
      CREATE TABLE b (id INTEGER)
      CREATE TABLE a (id INTEGER)
      CREATE INDEX b2 ON b (id)
      CREATE INDEX b1 ON b (id)
      CREATE VIEW w AS SELECT * FROM b
      CREATE VIEW v AS SELECT * FROM a
    SQL
    statements.each { |sql| source.execute(sql) }
    with_target do
      target = ActiveRecord::Base.connection
      [1, 0, 3, 2, 5, 4].each { |position| target.execute(statements[position]) }

      expect(dump(target, 'second', 'structure.sql', {})).to eq(dump(source, 'first', 'structure.sql', {}))
    end
  end
end
