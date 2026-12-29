# frozen_string_literal: true

require 'spec_helper'

RSpec.describe BetterStructureSql::SchemaDiff do
  def diff(old_sql, new_sql, dialect: :postgresql)
    described_class.new(old_sql, new_sql, dialect:)
  end

  def summary(diff)
    diff.changes.map { |change| [change.action, change.object_type, change.name] }
  end

  # Object type and name the diff gives a statement
  def subject_of(sql, dialect: :postgresql)
    changes = diff('', sql, dialect:).changes
    expect(changes.size).to eq(1)
    [changes.first.object_type, changes.first.name]
  end

  let(:users) do
    <<~SQL
      CREATE TABLE IF NOT EXISTS "users" (
        "id" bigint NOT NULL,
        "name" text
      );
    SQL
  end

  describe '#changes' do
    it 'reports added, removed and changed objects, sorted by type and name' do
      old_sql = "CREATE TABLE b (id integer);\nCREATE TABLE a (id integer);\nCREATE INDEX i ON a (id);"
      new_sql = "CREATE TABLE a (id bigint);\nCREATE TABLE c (id integer);\nCREATE INDEX i ON a (id);"

      changes = diff(old_sql, new_sql).changes

      expect(changes.map(&:to_h)).to eq(
        [
          { action: :changed, object_type: 'table', name: 'a', old_sql: 'CREATE TABLE a (id integer);', new_sql: 'CREATE TABLE a (id bigint);' },
          { action: :removed, object_type: 'table', name: 'b', old_sql: 'CREATE TABLE b (id integer);', new_sql: nil },
          { action: :added, object_type: 'table', name: 'c', old_sql: nil, new_sql: 'CREATE TABLE c (id integer);' }
        ].map { |change| change.merge(dialect: :postgresql) }
      )
    end

    it 'ignores the order of statements, section titles and blank lines' do
      old_sql = "-- Tables\n#{users}\nCREATE TABLE a (id integer);"
      new_sql = "CREATE TABLE a (id integer);\n\n\n#{users}"

      expect(diff(old_sql, new_sql)).to be_empty
    end

    it 'does not call an object removed when a dump has it once more, as after a bad merge' do
      twice = diff("#{users}\n#{users.sub('bigint', 'integer')}", users)

      expect(twice.changes.map { |change| [change.action, change.name, change.destructive?] }).to eq([[:changed, 'users', false]])
      expect(twice.to_s).to include('-  "id" integer NOT NULL,')
      expect(summary(diff(users, "#{users}\n#{users}"))).to eq([[:changed, 'table', 'users']])
    end

    # A dump says it several times for a partition: as it was created, attached, and as it is
    it 'finds the statements of one object in another order: the last one counts' do
      default = ->(value) { "ALTER TABLE \"logs_a\" ALTER COLUMN \"level\" SET DEFAULT #{value};" }

      expect(summary(diff("#{default[1]}\n#{users}\n#{default[2]}", "#{default[2]}\n#{default[1]}\n#{users}"))).to eq([[:changed, 'table setting', 'logs_a.level DEFAULT']])
    end

    describe 'a file with the line breaks of Windows, as git writes it there' do
      let(:sql) { "#{users}\nCREATE FUNCTION f() RETURNS text LANGUAGE sql AS $$\n  SELECT 'a'\n$$;\n" }

      it 'is the same schema' do
        expect(diff(sql.gsub("\n", "\r\n"), sql)).to be_empty
        expect(diff(sql, sql.gsub("\n", "\r\n"))).to be_empty
        expect(diff(sql.gsub("\n", "\r\n"), sql.sub("AS $$\n", "AS $$\r\n"))).to be_empty
        expect(diff(sql.gsub("\n", "\r\n"), sql.sub('text', 'jsonb')).to_s.lines.grep(/^[-+]/).map(&:chomp)).to eq(['-  "name" text', '+  "name" jsonb'])
      end

      it 'is something else than one such line break in a function, which the diff shows' do
        one = diff(sql, sql.sub("'a'\n", "'a'\r\n"))

        expect(summary(one)).to eq([[:changed, 'function', 'f()']])
        expect(one.to_s).to include("\n-  SELECT 'a'\n+  SELECT 'a'\\r\n")
      end
    end

    it 'reports migration versions, not the INSERT that lists them' do
      old_sql = %(INSERT INTO "schema_migrations" (version) VALUES\n('1'),\n('2'),\n('3')\nON CONFLICT DO NOTHING;)
      new_sql = %(INSERT INTO "schema_migrations" (version) VALUES\n('1'),\n('3')\nON CONFLICT DO NOTHING;\n) +
                %(INSERT INTO "schema_migrations" (version) VALUES\n('4')\nON CONFLICT DO NOTHING;)

      expect(diff(old_sql, new_sql).changes.map(&:to_h)).to eq(
        [
          { action: :removed, object_type: 'migration', name: '2', old_sql: "('2')", new_sql: nil },
          { action: :added, object_type: 'migration', name: '4', old_sql: nil, new_sql: "('4')" }
        ].map { |change| change.merge(dialect: :postgresql) }
      )
    end

    it 'finds no change when only the batches of the schema_migrations INSERT differ' do
      one = "INSERT IGNORE INTO `schema_migrations` (version) VALUES\n('1'),\n('2')\n;"
      two = "INSERT IGNORE INTO `schema_migrations` (version) VALUES\n('1')\n;\nINSERT IGNORE INTO `schema_migrations` (version) VALUES\n('2')\n;"

      expect(diff(one, two, dialect: :mysql)).to be_empty
    end

    it 'finds a migration version that is listed twice' do
      insert = ->(*versions) { %(INSERT INTO "schema_migrations" (version) VALUES\n#{versions.map { |version| "('#{version}')" }.join(",\n")}\nON CONFLICT DO NOTHING;) }

      [insert[1, 1, 2], "#{insert[1, 2]}\n#{insert[1, 2]}", "#{insert[1, 2]}\n#{insert[2]}"].each do |sql|
        expect(summary(diff(sql, insert[1, 2]))).to eq([[:changed, 'migration', 'schema_migrations']])
      end
      expect(summary(diff(insert[1, 1, 2], insert[1, 3]))).to eq([[:removed, 'migration', '2'], [:added, 'migration', '3']])
    end

    it 'finds a schema_migrations INSERT that lists the same versions and does not load' do
      insert = %(INSERT INTO "schema_migrations" (version) VALUES\n('1'),\n('2')\nON CONFLICT DO NOTHING;)
      broken = {
        'conflict markers' => insert.sub("('1'),", "<<<<<<< HEAD\n('1'),\n=======").sub("('2')", ">>>>>>> theirs\n('2')"),
        'the end cut off' => insert[/.*\('2'\)/m],
        'a comma too many' => insert.sub("('2')", "('2'),"),
        'a comma missing' => insert.sub("('1'),", "('1')")
      }

      broken.each { |damage, sql| expect([damage, *summary(diff(sql, insert))]).to eq([damage, [:changed, 'migration', 'schema_migrations']]) }
      expect(diff(broken['a comma too many'], insert).to_s).to include("changed migration schema_migrations\n@@ -1,4 +1,4 @@\n", "\n-('2'),\n+('2')\n")
    end

    it 'shows a statement it does not know, named by its text' do
      statement = "GRANT SELECT ON a TO #{'reader, ' * 20}writer;"
      change = diff('', "#{statement}\nGRANT SELECT ON b TO reader;").changes.first

      expect(change.to_h).to include(action: :added, object_type: 'statement', new_sql: statement)
      expect(change.name).to start_with('GRANT SELECT ON a TO reader, ').and end_with('...')
      expect(change.name.length).to eq(80)
    end

    it 'keeps unknown statements apart when only their ends differ' do
      long = 'reader, ' * 20

      expect(diff('', "GRANT SELECT ON a TO #{long}x;\nGRANT SELECT ON a TO #{long}y;").changes.size).to eq(2)
    end

    it 'keeps an overload apart from its siblings' do
      add = ->(type) { "CREATE OR REPLACE FUNCTION public.add(a #{type}, b #{type})\n RETURNS #{type}\n LANGUAGE sql\nAS $function$ SELECT a + b $function$;" }

      expect(summary(diff("#{add['integer']}\n#{add['numeric']}", "#{add['integer']}\n#{add['text']}"))).to eq(
        [[:removed, 'function', 'add(a numeric, b numeric)'], [:added, 'function', 'add(a text, b text)']]
      )
    end

    it 'treats a new default value as a change of the same function' do
      function = ->(default) { "CREATE FUNCTION f(a text DEFAULT #{default}, b numeric DEFAULT round(1.5, 0)) RETURNS text LANGUAGE sql AS $$ SELECT a $$;" }

      expect(summary(diff(function["'x, (y'::text"], function["'z'::text"]))).to eq([[:changed, 'function', 'f(a text, b numeric)']])
    end
  end

  describe 'the firing order of triggers' do
    def trigger(name, moment = 'BEFORE INSERT', table: 'users')
      "CREATE TRIGGER #{name} #{moment} ON #{table} FOR EACH ROW BEGIN SELECT 1; END;"
    end

    def dump(*names)
      names.map { |name| trigger(name) }.join("\n\n")
    end

    it 'is part of the schema where the dump decides it' do
      %i[mysql sqlite].each do |dialect|
        changed = diff(dump('a', 'b'), dump('b', 'a'), dialect:)

        expect(changed.changes.map(&:to_h)).to eq(
          [{ action: :changed, object_type: 'trigger order', name: 'BEFORE INSERT on users', old_sql: "a\nb", new_sql: "b\na", dialect: }]
        )
        expect(changed.to_s).to eq("Schema changes: 1 changed\n\nchanged trigger order BEFORE INSERT on users\n@@ -1,2 +1,2 @@\n-a\n b\n+a")
      end
    end

    it 'does not matter on PostgreSQL, which fires triggers by name' do
      expect(diff(dump('a', 'b'), dump('b', 'a'))).to be_empty
    end

    it 'only matters among triggers of the same table, timing and event' do
      triggers = [trigger('a'), trigger('b', 'AFTER INSERT'), trigger('c', 'BEFORE UPDATE'), trigger('d', table: 'posts')]

      %i[mysql sqlite].each { |dialect| expect(diff(triggers.join("\n"), triggers.reverse.join("\n"), dialect:)).to be_empty }
    end

    it 'does not change when a trigger is added, removed or changed' do
      expect(summary(diff(dump('a', 'b'), dump('c', 'a', 'd', 'b'), dialect: :mysql))).to eq([[:added, 'trigger', 'c on users'], [:added, 'trigger', 'd on users']])
      expect(summary(diff(dump('a', 'b', 'c'), dump('a', 'c'), dialect: :mysql))).to eq([[:removed, 'trigger', 'b on users']])
      expect(summary(diff(dump('a', 'b'), dump('a', 'b').sub('SELECT 1', 'SELECT 2'), dialect: :mysql))).to eq([[:changed, 'trigger', 'a on users']])
    end

    it 'is found in spite of comments, quotes, defaults, column lists, several events and session settings' do
      sqlite = ['CREATE TRIGGER "a" /* AFTER */ UPDATE OF "insert", x ON [users] BEGIN SELECT 1; END;', 'CREATE TRIGGER IF NOT EXISTS b BEFORE UPDATE ON Users BEGIN SELECT 1; END;']
      expect(summary(diff(sqlite.join("\n"), sqlite.reverse.join("\n"), dialect: :sqlite))).to eq([[:changed, 'trigger order', 'BEFORE UPDATE on users']])

      mariadb = [trigger('`a`', 'AFTER INSERT OR DELETE'), "SET @saved_sql_mode = @@sql_mode, sql_mode = '';\n#{trigger('`b`', 'AFTER DELETE')}\nSET sql_mode = @saved_sql_mode;"]
      expect(summary(diff(mariadb.join("\n"), mariadb.reverse.join("\n"), dialect: :mysql))).to eq([[:changed, 'trigger order', 'AFTER DELETE on users']])
    end
  end

  # Dumps before 1.0 have three statements where later ones say "bigserial"
  describe 'a serial column' do
    def spelled_out(table, column, type: 'bigint', rest: '')
      sequence = "#{table}_#{column}_seq"
      limits = { 'bigint' => 9_223_372_036_854_775_807, 'integer' => 2_147_483_647, 'smallint' => 32_767 }
      as = "\n  AS #{type}" unless type == 'bigint'
      name = sequence.match?(/\A[a-z_0-9]+\z/) ? sequence : %("#{sequence}")
      [
        %(CREATE SEQUENCE IF NOT EXISTS "#{sequence}"#{as}\n  START WITH 1\n  MINVALUE 1\n  MAXVALUE #{limits[type]};),
        %(CREATE TABLE IF NOT EXISTS "#{table}" (\n  "#{column}" #{type} NOT NULL DEFAULT nextval('#{name}'::regclass)#{rest},\n  PRIMARY KEY ("#{column}")\n);),
        %(ALTER SEQUENCE "#{sequence}" OWNED BY "#{table}"."#{column}";)
      ]
    end

    def serial(table, column, type: 'bigserial', rest: '')
      %(CREATE TABLE IF NOT EXISTS "#{table}" (\n  "#{column}" #{type}#{rest},\n  PRIMARY KEY ("#{column}")\n);)
    end

    it 'is the same however a dump spells it' do
      { %w[users id] => %w[bigint bigserial], %w[users n] => %w[integer serial], ['Odd Name', 'My Id'] => %w[smallint smallserial] }.each do |(table, column), (old, new)|
        old_sql = spelled_out(table, column, type: old).join("\n\n")

        expect(diff(old_sql, serial(table, column, type: new))).to be_empty
        expect(diff(serial(table, column, type: new), old_sql)).to be_empty
      end
    end

    it 'does not hide what else changed: another sequence that is gone, another column, another start' do
      old_sql = [*spelled_out('users', 'id'), %(CREATE SEQUENCE IF NOT EXISTS "codes"\n  START WITH 1;)].join("\n\n")

      expect(summary(diff(old_sql, serial('users', 'id')))).to eq([[:removed, 'sequence', 'codes']])
      expect(diff(old_sql, serial('users', 'id')).changes.first).to be_destructive
      expect(summary(diff(old_sql, "#{serial('users', 'id', rest: ",\n  \"age\" integer")}\nCREATE SEQUENCE IF NOT EXISTS \"codes\"\n  START WITH 1;"))).to eq([[:changed, 'table', 'users']])
      expect(summary(diff(spelled_out('users', 'id').join("\n").sub('START WITH 1', 'START WITH 5'), serial('users', 'id')))).to eq([[:changed, 'sequence', 'users_id_seq']])
    end

    it 'shows the statements of the dump when both have the short spelling' do
      expect(summary(diff('', serial('users', 'id')))).to eq([[:added, 'table', 'users']])
      expect(summary(diff(serial('users', 'id'), ''))).to eq([[:removed, 'table', 'users']])
    end

    it 'is a loss when the column keeps its type and nothing else' do
      plain = serial('users', 'id').sub('bigserial', 'bigint NOT NULL')
      lost = diff(serial('users', 'id'), plain)

      expect(lost.changes.flat_map(&:risks).map(&:to_s)).to eq(['destructive: drops the default of column "id" and its sequence, with the current value'])
      expect(lost.to_s).to include("-  \"id\" bigserial,\n+  \"id\" bigint NOT NULL,\n")
      expect(diff(plain, serial('users', 'id')).changes.flat_map(&:risks)).to be_empty
      expect(diff(serial('users', 'id'), serial('users', 'id', type: 'serial')).changes.flat_map(&:risks).map(&:to_s))
        .to eq(['destructive: changes column "id" from bigserial to serial'])
      expect(summary(diff(spelled_out('users', 'id').join("\n\n"), plain))).to eq([[:removed, 'sequence', 'users_id_seq'], [:removed, 'sequence owner', 'users_id_seq'], [:changed, 'table', 'users']])
    end
  end

  # SQLite and MySQL store them, and dumps before 1.0 have them: with the tags on in development only, the schema of a
  # developer's dump and that of CI are the same
  describe 'the comments of query log tags' do
    it 'are no difference, at the end of a statement and in a table' do
      tagged = <<~SQL
        CREATE TABLE "users" ("id" integer, "name" varchar /*application='Blog'*/, "age" integer /*application:Blog,pid:12*/) STRICT /*application='Blog'*/;
        CREATE INDEX "i" ON "users" ("id") /*application='Blog'*/;
      SQL
      plain = %(CREATE TABLE "users" ("id" integer, "name" varchar, "age" integer) STRICT;\nCREATE INDEX "i" ON "users" ("id");\n)

      expect(diff(tagged, plain, dialect: :sqlite)).to be_empty
      expect(diff(plain, tagged, dialect: :sqlite)).to be_empty
      expect(diff("CREATE PROCEDURE `p`() BEGIN SELECT 1; END /*application='Blog'*/;", 'CREATE PROCEDURE `p`() BEGIN SELECT 1; END;', dialect: :mysql)).to be_empty
    end

    it 'leaves the comments that somebody wrote' do
      ['/* for the report */', "/*reason='slow'*/"].each do |comment|
        expect(summary(diff(%(CREATE INDEX "i" ON "users" ("id") #{comment};), 'CREATE INDEX "i" ON "users" ("id");', dialect: :sqlite))).to eq([[:changed, 'index', 'i on users']])
      end
    end
  end

  # Dumps before 1.0 have a statement for each, later ones write them into the table
  describe 'the keys of a MySQL table' do
    let(:columns) { ['`id` bigint NOT NULL AUTO_INCREMENT', "`email` varchar(50) DEFAULT 'KEY `x` (a), b'", '`account_id` bigint', 'PRIMARY KEY (`id`)'] }
    let(:keys) do
      {
        "KEY `a,(b` (`email`(5), `id` DESC) COMMENT 'it''s; \\\\ x'" => "CREATE INDEX `a,(b` ON `users` (`email`(5), `id` DESC) COMMENT 'it''s; \\\\ x';",
        'UNIQUE KEY `u` (`email`) USING BTREE' => 'CREATE UNIQUE INDEX `u` ON `users` (`email`) USING BTREE;',
        'FULLTEXT KEY `f` (`email`) WITH PARSER `ngram`' => 'CREATE FULLTEXT INDEX `f` ON `users` (`email`) WITH PARSER `ngram`;',
        'SPATIAL KEY `s` (`place`)' => 'CREATE SPATIAL INDEX `s` ON `users` (`place`);',
        'KEY `e` ((lower(cast(`email` as char charset utf8mb4))), `id`)' => 'CREATE INDEX `e` ON `users` ((lower(cast(`email` as char charset utf8mb4))), `id`);',
        'CONSTRAINT `fk` FOREIGN KEY (`account_id`) REFERENCES `accounts` (`id`) ON DELETE CASCADE' =>
          'ALTER TABLE `users` ADD CONSTRAINT `fk` FOREIGN KEY (`account_id`) REFERENCES `accounts` (`id`) ON DELETE CASCADE;'
      }
    end

    def table(*lines, name: 'users') = "CREATE TABLE IF NOT EXISTS `#{name}` (\n#{lines.map { |line| "  #{line}" }.join(",\n")}\n) ENGINE=InnoDB DEFAULT COLLATE=utf8mb4_bin;"

    def changes(old_sql, new_sql) = summary(diff(old_sql, new_sql, dialect: :mysql))

    it 'are the same wherever they are written' do
      inside = table(*columns, *keys.keys)
      outside = [table(*columns), *keys.values].join("\n\n")

      expect(changes(outside, inside)).to eq([])
      expect(changes(inside, outside)).to eq([])
    end

    it 'are named when they change, and flagged no more than before' do
      check = 'CONSTRAINT `c` CHECK ((`id` > 0))'
      old_sql = table(*columns, 'KEY `a` (`email`)', 'KEY `b` (`id`)', keys.keys.last, check)
      new_sql = table(*columns, 'KEY `b` (`email`)', 'UNIQUE KEY `n` (`id`)', check)
      found = diff(old_sql, new_sql, dialect: :mysql)

      expect(summary(found)).to eq([[:removed, 'foreign key', 'fk on users'], [:removed, 'index', 'a on users'], [:changed, 'index', 'b on users'], [:added, 'index', 'n on users']])
      expect(found.changes.flat_map(&:risks)).to eq([])
      expect(changes(old_sql, table(*columns, 'KEY `a` (`email`)', 'KEY `b` (`id`)', keys.keys.last))).to eq([[:changed, 'table', 'users']])
    end

    # What they are for: a foreign key to a table that comes later
    it 'make the settings of the header count, which older dumps do not have' do
      settings = "SET foreign_key_checks = 0;\nSET restrict_fk_on_non_standard_key = OFF;\n\n"
      inside = table(*columns, keys.keys.last)
      outside = [table(*columns), keys.values.last].join("\n\n")

      expect(changes(outside, settings + inside)).to eq([])
      expect(changes(settings + inside, outside)).to eq([])
      expect(changes(inside, settings + inside)).to eq([[:added, 'setting', 'foreign_key_checks'], [:added, 'setting', 'restrict_fk_on_non_standard_key']])
      expect(changes(settings + inside, settings.sub('= 0', '= 1') + inside)).to eq([[:changed, 'setting', 'foreign_key_checks']])
      expect(changes(outside, "SET unique_checks = 0;\n\n#{outside}")).to eq([[:added, 'setting', 'unique_checks']])
    end

    it 'does not hide a key that is gone in the dump of another version' do
      outside = [table(*columns), 'CREATE INDEX `a` ON `users` (`email`);', 'CREATE INDEX `b` ON `users` (`id`);'].join("\n\n")

      expect(changes(outside, table(*columns, 'KEY `b` (`id`)'))).to eq([[:removed, 'index', 'a on users']])
    end

    # There the first one without nullable columns stands in for the primary key, and a dump has it in front
    it 'have an order that counts in a table without a primary key' do
      header = "SET foreign_key_checks = 0;\n\n"
      sides = [%w[k1 k2 a], %w[k2 k1 a]].map { |names| names.map { |name| "UNIQUE KEY `#{name}` (`#{name}`)" } }
      ours, theirs = sides.map { |lines| header + table('`k1` int NOT NULL', '`k2` int NOT NULL', '`a` int NOT NULL', *lines) }

      expect(diff(ours, theirs, dialect: :mysql).changes.map(&:to_h)).to eq(
        [{ action: :changed, object_type: 'key order', name: 'users', old_sql: "k1\nk2\na", new_sql: "k2\nk1\na", dialect: :mysql }]
      )
      expect(changes(ours, ours.sub('  UNIQUE KEY `k2` (`k2`),', "  UNIQUE KEY `0` (`a`),\n  UNIQUE KEY `k2` (`k2`),"))).to eq([[:added, 'index', '0 on users']])
      # With a primary key they are sorted by name, and mean nothing
      with_primary_key = [ours, theirs].map { |sql| sql.sub('`a` int NOT NULL,', "`a` int NOT NULL,\n  PRIMARY KEY (`a`),") }
      expect(changes(*with_primary_key)).to eq([])
    end

    it 'have no such order in dumps before 1.0, which sorted them by name' do
      lines = ['`k1` int NOT NULL', '`k2` int NOT NULL']
      indexes = %w[k1 k2].map { |name| "CREATE UNIQUE INDEX `#{name}` ON `users` (`#{name}`);" }
      inside = "SET foreign_key_checks = 0;\n\n#{table(*lines, 'UNIQUE KEY `k2` (`k2`)', 'UNIQUE KEY `k1` (`k1`)')}"

      expect(changes([table(*lines), *indexes].join("\n\n"), inside)).to eq([])
      # Tables with session settings had them inside
      expect(changes(table(*lines, 'UNIQUE KEY `k1` (`k1`)', 'UNIQUE KEY `k2` (`k2`)'), inside)).to eq([])
    end

    it 'does not take a column, a default or a comment for a key' do
      sql = table('`KEY` int', "`a` varchar(50) DEFAULT 'x,\n  KEY `b` (`c`)' COMMENT 'CONSTRAINT `f` FOREIGN KEY (`a`)'")

      expect(described_class.statements(sql, :mysql)).to eq([sql])
    end
  end

  describe 'statements with session settings of their own' do
    def routine(body, mode)
      "SET @saved_collation_connection = @@collation_connection, @saved_sql_mode = @@sql_mode, collation_connection = 'latin1_swedish_ci', sql_mode = '#{mode}';\n" \
        "CREATE PROCEDURE `p`() SELECT #{body};\nSET collation_connection = @saved_collation_connection, sql_mode = @saved_sql_mode;"
    end

    it 'are one object with the settings' do
      changes = diff(routine(1, 'ANSI'), routine(1, 'TRADITIONAL'), dialect: :mysql).changes

      expect(changes.map(&:to_h)).to eq(
        [{ action: :changed, object_type: 'procedure', name: 'p', old_sql: routine(1, 'ANSI'), new_sql: routine(1, 'TRADITIONAL'), dialect: :mysql }]
      )
      expect(summary(diff('', routine(1, 'ANSI'), dialect: :mysql))).to eq([[:added, 'procedure', 'p']])
      expect(summary(diff("CREATE PROCEDURE `p`() SELECT 1;\n#{routine(1, 'ANSI').gsub('`p`', '`q`')}", routine(2, 'ANSI'), dialect: :mysql)))
        .to eq([[:changed, 'procedure', 'p'], [:removed, 'procedure', 'q']])
    end

    it 'still show the columns a table lost' do
      table = ->(columns) { "SET @saved_x = @@x, x = 'ON';\nCREATE TABLE `t` (\n#{columns}\n);\nSET x = @saved_x;" }

      expect(diff(table["  `a` int,\n  `b` int"], table['  `a` int'], dialect: :mysql).changes.flat_map(&:risks).map(&:reason)).to eq(['drops column `b`'])
    end
  end

  describe 'naming of objects' do
    {
      'SET client_encoding = \'UTF8\';' => %w[setting client_encoding],
      'SET search_path TO "$user", public;' => %w[setting search_path],
      'CREATE SCHEMA IF NOT EXISTS "ext";' => %w[schema ext],
      'CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA "ext";' => ['extension', '"uuid-ossp"'],
      %q(CREATE COLLATION "ci" (provider = icu, locale = 'und');) => %w[collation ci],
      %q(CREATE TYPE "status" AS ENUM ('a', 'b');) => %w[type status],
      'CREATE DOMAIN "email" AS text NOT NULL;' => %w[domain email],
      'CREATE TEXT SEARCH CONFIGURATION "en" (PARSER = "default");' => ['text search configuration', 'en'],
      'ALTER TEXT SEARCH CONFIGURATION "en" ADD MAPPING FOR word, asciiword WITH english_stem;' => ['text search mapping', 'word, asciiword on en'],
      'CREATE SEQUENCE IF NOT EXISTS "users_id_seq" START WITH 1;' => %w[sequence users_id_seq],
      'ALTER SEQUENCE "users_id_seq" OWNED BY "users"."id";' => ['sequence owner', 'users_id_seq'],
      'ALTER SEQUENCE "users_id_seq" AS bigint START WITH 1 RESTART;' => ['sequence type', 'users_id_seq'],
      'CREATE UNLOGGED TABLE IF NOT EXISTS "Users" (id integer);' => %w[table Users],
      'CREATE TABLE IF NOT EXISTS "a.b" (id integer);' => ['table', '"a.b"'],
      'CREATE UNIQUE INDEX "i" ON ONLY public."Users" USING btree (id);' => ['index', 'i on Users'],
      'CREATE STATISTICS public.stats (ndistinct) ON a, b FROM t;' => %w[statistics stats],
      'ALTER TABLE "orders" ADD CONSTRAINT "fk" FOREIGN KEY (a) REFERENCES b(id);' => ['foreign key', 'fk on orders'],
      'ALTER TABLE "orders" ADD CONSTRAINT "positive" CHECK (a > 0) NOT VALID;' => ['constraint', 'positive on orders'],
      'ALTER DOMAIN "email" ADD CONSTRAINT "at" CHECK (VALUE ~ \'@\') NOT VALID;' => ['constraint', 'at on email'],
      'ALTER TABLE ONLY "orders" REPLICA IDENTITY USING INDEX "i";' => ['table setting', 'orders REPLICA IDENTITY'],
      'ALTER TABLE "orders" CLUSTER ON "i";' => ['table setting', 'orders CLUSTER'],
      'ALTER TABLE ONLY "orders" ALTER COLUMN "status" SET STATISTICS 500;' => ['table setting', 'orders.status STATISTICS'],
      'ALTER TABLE ONLY "orders" ALTER COLUMN "status" SET (n_distinct=5);' => ['table setting', 'orders.status OPTIONS'],
      'ALTER TABLE ONLY "orders" ALTER COLUMN "status" SET NOT NULL;' => ['table setting', 'orders.status NOT NULL'],
      'ALTER TABLE ONLY "orders" ALTER COLUMN "status" SET DEFAULT 1;' => ['table setting', 'orders.status DEFAULT'],
      'ALTER TABLE ONLY "orders" ALTER COLUMN "status" DROP DEFAULT;' => ['table setting', 'orders.status DEFAULT'],
      'ALTER TABLE ONLY "orders" ALTER COLUMN "id" ADD GENERATED ALWAYS AS IDENTITY (START WITH 40);' => ['table setting', 'orders.id IDENTITY'],
      'ALTER TABLE ONLY "parts" ATTACH PARTITION "parts_1" FOR VALUES IN (1);' => ['partition', 'parts_1 on parts'],
      'CREATE AGGREGATE "total"(integer) (SFUNC = int4pl, STYPE = integer);' => ['aggregate', 'total(integer)'],
      'CREATE DEFAULT CONVERSION "c" FOR \'UTF8\' TO \'LATIN1\' FROM f;' => %w[conversion c],
      'ALTER INDEX "i" ALTER COLUMN 2 SET STATISTICS 500;' => ['index setting', 'i.2 STATISTICS'],
      'CREATE OR REPLACE VIEW "v" AS SELECT 1;' => %w[view v],
      'CREATE MATERIALIZED VIEW IF NOT EXISTS "mv" AS SELECT 1;' => ['materialized view', 'mv'],
      'CREATE PROCEDURE public.reset(IN p_user bigint) LANGUAGE sql AS $$ SELECT 1 $$;' => ['procedure', 'reset(IN p_user bigint)'],
      'CREATE CONSTRAINT TRIGGER t AFTER UPDATE OF "a on b", c ON public.orders FOR EACH ROW EXECUTE FUNCTION f();' => ['trigger', 't on orders'],
      'ALTER TABLE ONLY "public"."orders" ENABLE REPLICA TRIGGER "t";' => ['trigger firing mode', 't on orders'],
      'CREATE RULE r AS ON INSERT TO public.orders DO INSTEAD NOTHING;' => ['rule', 'r on orders'],
      'ALTER TABLE "orders" ENABLE ROW LEVEL SECURITY;' => ['row level security', 'orders'],
      'ALTER TABLE "orders" FORCE ROW LEVEL SECURITY;' => ['forced row level security', 'orders'],
      'CREATE POLICY "p" ON "orders" TO admin USING (true);' => ['policy', 'p on orders'],
      'COMMENT ON TABLE "Users" IS \'x\';' => ['comment', 'table Users'],
      'COMMENT ON COLUMN "Users"."a IS b" IS \'x\';' => ['comment', 'column Users."a IS b"'],
      'COMMENT ON FUNCTION add(a integer) IS \'x\';' => ['comment', 'function add(a integer)'],
      'COMMENT ON TRIGGER "t" ON "orders" IS \'x\';' => ['comment', 'trigger t ON orders'],
      'COMMENT ON MATERIALIZED VIEW "mv" IS \'x\';' => ['comment', 'materialized view mv']
    }.each do |sql, (object_type, name)|
      it "names #{sql}" do
        expect(subject_of(sql)).to eq([object_type, name])
      end
    end

    {
      'CREATE FULLTEXT INDEX `ft` ON `accounts` (`bio`);' => ['index', 'ft on accounts'],
      'CREATE VECTOR INDEX `vi` ON `accounts` (`v`);' => ['index', 'vi on accounts'],
      'CREATE PROCEDURE `p`(IN x INT) SELECT x;' => %w[procedure p],
      'CREATE ALGORITHM=MERGE DEFINER=`root`@`%` SQL SECURITY DEFINER VIEW `v` AS select 1;' => %w[view v],
      'CREATE TRIGGER `t` BEFORE INSERT ON `accounts` FOR EACH ROW SET NEW.a = 1;' => ['trigger', 't on accounts'],
      "CREATE TRIGGER /* c1; */ `t` -- it's c2;\n  BEFORE /* on x */ INSERT ON accounts FOR EACH ROW SET NEW.a = 1;" => ['trigger', 't on accounts'],
      'CREATE AGGREGATE FUNCTION `total`(x INT) RETURNS int BEGIN RETURN 1; END;' => %w[function total],
      "SET @saved_sql_mode = @@sql_mode, sql_mode = 'ORACLE';\nCREATE PACKAGE BODY `pkg` AS PROCEDURE p AS BEGIN SELECT 1; END; END;\nSET sql_mode = @saved_sql_mode;" => ['package body', 'pkg'],
      'CREATE EVENT `nightly` ON SCHEDULE EVERY 1 DAY DO DELETE FROM logs;' => %w[event nightly],
      'ALTER TABLE `users` COMMENT \'people\';' => ['comment', 'table users']
    }.each do |sql, (object_type, name)|
      it "names #{sql} on MySQL" do
        expect(subject_of(sql, dialect: :mysql)).to eq([object_type, name])
      end
    end

    {
      'PRAGMA user_version = 3;' => %w[pragma user_version],
      'CREATE VIRTUAL TABLE docs USING fts5(body);' => %w[table docs],
      'CREATE TABLE [users] (id integer);' => %w[table users],
      'CREATE TABLE [my users] (id integer);' => ['table', '"my users"'],
      'CREATE TABLE `my users` (id integer);' => ['table', '"my users"'],
      'CREATE TRIGGER trg AFTER INSERT ON users BEGIN SELECT 1; END;' => ['trigger', 'trg on users']
    }.each do |sql, (object_type, name)|
      it "names #{sql} on SQLite" do
        expect(subject_of(sql, dialect: :sqlite)).to eq([object_type, name])
      end
    end
  end

  describe '#to_s' do
    it 'says so when nothing changed' do
      expect(diff(users, users).to_s).to eq('No schema changes')
    end

    it 'prints a summary, then every object with its line diff' do
      old_sql = "#{users}\nCREATE INDEX i ON users (id);\nINSERT INTO \"schema_migrations\" (version) VALUES\n('1')\nON CONFLICT DO NOTHING;"
      new_sql = <<~SQL
        CREATE TABLE IF NOT EXISTS "users" (
          "id" bigint NOT NULL,
          "name" text,
          "age" integer
        );
        CREATE VIEW v AS
        SELECT 1;
        INSERT INTO "schema_migrations" (version) VALUES
        ('1'),
        ('2')
        ON CONFLICT DO NOTHING;
      SQL

      expect(diff(old_sql, new_sql).to_s).to eq(<<~TEXT.chomp)
        Schema changes: 2 added, 1 changed, 1 removed

        removed index i on users
        -CREATE INDEX i ON users (id);

        added migration 2

        changed table users
        @@ -1,4 +1,5 @@
         CREATE TABLE IF NOT EXISTS "users" (
           "id" bigint NOT NULL,
           "name" text,
        +  "age" integer
         );

        added view v
        +CREATE VIEW v AS
        +SELECT 1;
      TEXT
    end

    it 'counts and prints what is destructive and what weakens security' do
      old_sql = 'CREATE TABLE a (id integer, b text);CREATE TABLE c (id integer);ALTER TABLE c ENABLE ROW LEVEL SECURITY;'
      new_sql = 'CREATE TABLE a (id smallint);'

      expect(diff(old_sql, new_sql).to_s).to eq(<<~TEXT.chomp)
        Schema changes: 1 changed, 2 removed (2 destructive, 1 security)

        removed row level security c
        ! security: switches row level security off
        -ALTER TABLE c ENABLE ROW LEVEL SECURITY;

        changed table a
        ! destructive: changes column id from integer to smallint
        ! destructive: drops column b
        @@ -1,4 +1,3 @@
         CREATE TABLE a (
        -  id integer,
        -  b text
        +  id smallint
         );

        removed table c
        ! destructive: drops the table and its rows
        -CREATE TABLE c (id integer);
      TEXT
    end
  end

  describe 'Change#hunks' do
    def hunks(old_sql, new_sql, **)
      diff(old_sql, new_sql, **).changes.first.hunks
    end

    def text(hunk)
      hunk.lines.map { |line| [line.kind, line.line] }
    end

    def function(*body)
      "CREATE FUNCTION f() RETURNS void LANGUAGE plpgsql AS $$\n#{body.join("\n")}\n$$;"
    end

    it 'keeps three lines of context and splits distant changes' do
      lines = (1..30).map { |number| "line #{number}" }
      changed = lines.dup
      changed[4] = 'changed 5'
      changed.insert(20, 'inserted')

      first, second = hunks(function(*lines), function(*changed))

      expect(first.header).to eq('@@ -3,7 +3,7 @@')
      expect(text(first)).to eq(
        [
          [:context, 'line 2'], [:context, 'line 3'], [:context, 'line 4'],
          [:removed, 'line 5'], [:added, 'changed 5'],
          [:context, 'line 6'], [:context, 'line 7'], [:context, 'line 8']
        ]
      )
      expect(second.header).to eq('@@ -19,6 +19,7 @@')
      expect(text(second).map(&:first)).to eq(%i[context context context added context context context])
    end

    it 'joins changes whose contexts touch' do
      lines = (1..20).map { |number| "line #{number}" }
      near = lines.dup.tap { |copy| copy[5] = copy[12] = 'x' }
      far = lines.dup.tap { |copy| copy[5] = copy[13] = 'x' }

      expect(hunks(function(*lines), function(*near)).size).to eq(1)
      expect(hunks(function(*lines), function(*far)).size).to eq(2)
    end

    it 'finds the shortest difference between moved and edited lines' do
      expect(text(hunks(function(*%w[a b c a b b a]), function(*%w[c b a b a c])).first).drop(1)).to eq(
        [
          [:removed, 'a'], [:removed, 'b'], [:context, 'c'], [:added, 'b'], [:context, 'a'],
          [:context, 'b'], [:removed, 'b'], [:context, 'a'], [:added, 'c'], [:context, '$$;']
        ]
      )
    end

    it 'does not report the comma a column gains when another one follows it' do
      table = ->(*columns) { "CREATE TABLE t (\n#{columns.map { |column| "  #{column}" }.join(",\n")}\n);" }

      hunk = hunks(table['a int', 'b int'], table['a int', 'b int', 'c int']).first

      expect(text(hunk)).to eq(
        [[:context, 'CREATE TABLE t ('], [:context, '  a int,'], [:context, '  b int,'], [:added, '  c int'], [:context, ');']]
      )
    end

    it 'reports a comma that disappears inside a value, whatever else changes' do
      old_sql = "CREATE TABLE t (\n  a text DEFAULT 'x,\ny',\n  b int\n);"
      new_sql = "CREATE TABLE t (\n  a text DEFAULT 'x\ny',\n  b int,\n  c int\n);"

      expect(diff(old_sql, new_sql).changes.sole.to_s.lines(chomp: true).grep(/\A[+-]/)).to eq(["-  a text DEFAULT 'x,", "+  a text DEFAULT 'x", '+  c int'])
    end

    it 'reports a comma when it is the only difference' do
      hunk = hunks("CREATE TABLE t (\na text DEFAULT 'x,\ny');", "CREATE TABLE t (\na text DEFAULT 'x\ny');").first

      expect(text(hunk)).to include([:removed, "a text DEFAULT 'x,"], [:added, "a text DEFAULT 'x"])
    end

    it 'breaks a table SQLite stores on one line into its columns' do
      old_sql = %q[CREATE TABLE "t" ("id" integer PRIMARY KEY, "note" varchar DEFAULT 'a, (b', "price" decimal(10,2)) STRICT;]
      new_sql = %q[CREATE TABLE "t" ("id" integer PRIMARY KEY, "note" varchar DEFAULT 'a, (b', "price" decimal(12,2), "x" text) STRICT;]

      expect(text(hunks(old_sql, new_sql, dialect: :sqlite).first)).to eq(
        [
          [:context, 'CREATE TABLE "t" ('],
          [:context, '  "id" integer PRIMARY KEY,'],
          [:context, %q[  "note" varchar DEFAULT 'a, (b',]],
          [:removed, '  "price" decimal(10,2)'],
          [:added, '  "price" decimal(12,2),'],
          [:added, '  "x" text'],
          [:context, ') STRICT;']
        ]
      )
    end
  end

  describe 'Change#risks' do
    def risks(old_sql, new_sql, **)
      diff(old_sql, new_sql, **).changes.flat_map(&:risks).map(&:to_s)
    end

    def column_risks(old_type, new_type, dialect: :postgresql)
      risks("CREATE TABLE t (c #{old_type});", "CREATE TABLE t (c #{new_type});", dialect:)
    end

    it 'flags dropping what holds data' do
      expect(risks('CREATE TABLE t (a int);', '')).to eq(['destructive: drops the table and its rows'])
      expect(risks('CREATE SEQUENCE s;', '')).to eq(['destructive: drops the sequence and its current value'])
      expect(diff('CREATE TABLE t (a int);', '').changes.first).to be_destructive
    end

    it 'flags row level security that goes away, without calling it destructive' do
      expect(risks('CREATE POLICY p ON t USING (true);', '')).to eq(['security: drops a row level security policy'])
      expect(risks('ALTER TABLE t ENABLE ROW LEVEL SECURITY;', '')).to eq(['security: switches row level security off'])
      expect(risks('ALTER TABLE t FORCE ROW LEVEL SECURITY;', '')).to eq(['security: exempts the table owner from row level security'])
      expect(diff('CREATE POLICY p ON t USING (true);', '').changes.first).not_to be_destructive
    end

    it 'flags row level security that a statement switches off' do
      expect(risks('ALTER TABLE t ENABLE ROW LEVEL SECURITY;', 'ALTER TABLE t DISABLE ROW LEVEL SECURITY;')).to eq(['security: switches row level security off'])
      expect(risks('ALTER TABLE t FORCE ROW LEVEL SECURITY;', "ALTER TABLE t\nNO\tFORCE ROW LEVEL SECURITY;"))
        .to eq(['security: exempts the table owner from row level security'])
      expect(risks('ALTER TABLE t DISABLE ROW LEVEL SECURITY;', 'ALTER TABLE t ENABLE ROW LEVEL SECURITY;')).to be_empty
      expect(risks('ALTER TABLE "x DISABLE ROW y" DISABLE ROW LEVEL SECURITY;', 'ALTER TABLE "x DISABLE ROW y" ENABLE ROW LEVEL SECURITY;')).to be_empty
    end

    it 'flags a changed policy: its text does not tell whether it lets more rows through' do
      expect(risks('CREATE POLICY p ON t USING (owner = CURRENT_USER);', 'CREATE POLICY p ON t USING (true);'))
        .to eq(['security: changes who can see or write which rows'])
    end

    it 'flags a new policy, which lets more rows through unless it is a restrictive one' do
      expect(risks('', 'CREATE POLICY p ON t USING (true);')).to eq(['security: adds a policy that lets more rows through'])
      expect(risks('', 'CREATE POLICY "AS RESTRICTIVE" ON t USING (true);')).to eq(['security: adds a policy that lets more rows through'])
      expect(risks('', 'CREATE POLICY "p" ON "t" AS RESTRICTIVE FOR UPDATE USING (true);')).to be_empty
    end

    it 'does not flag what the schema alone recreates' do
      expect(risks("CREATE INDEX i ON t (a);CREATE VIEW v AS SELECT 1;ALTER TABLE t ADD CONSTRAINT c CHECK (a > 0);CREATE TYPE e AS ENUM ('a');", '')).to be_empty
      expect(risks('', 'CREATE TABLE t (a int);')).to be_empty
    end

    it 'flags a PostgreSQL enum that lost values, not one that gained some' do
      old_sql = "CREATE TYPE public.state AS ENUM ('new', 'on hold, paid', 'done');"
      new_sql = "CREATE TYPE public.state AS ENUM ('new', 'done', 'gone');"

      expect(risks(old_sql, new_sql)).to eq(["destructive: removes enum value 'on hold, paid'"])
      expect(risks("CREATE TYPE state AS ENUM ('new');", new_sql)).to be_empty
      expect(risks('CREATE TYPE pair AS (a text, b text);', 'CREATE TYPE pair AS (a text);')).to be_empty
    end

    it 'flags dropped columns and NOT NULL on an existing one' do
      old_sql = %q(CREATE TABLE t ("a" int, "b" numeric(10,2) DEFAULT 1.5, c text DEFAULT 'NOT NULL, x int', d text NOT NULL, PRIMARY KEY (a), CHECK (d IS NOT NULL));)
      new_sql = 'CREATE TABLE t ("a" int, c text NOT NULL, d text NOT NULL, e int NOT NULL);'

      expect(risks(old_sql, new_sql)).to eq(['destructive: drops column "b"', 'destructive: makes column c NOT NULL: fails if it holds a NULL'])
    end

    it 'flags the columns of a table that has none left, not of one that has them from another relation' do
      old_sql = %(CREATE TABLE IF NOT EXISTS "t" (\n  a int,\n  b int\n);)

      expect(risks(old_sql, %(CREATE TABLE IF NOT EXISTS "t" (\n\n);))).to eq(['destructive: drops column a', 'destructive: drops column b'])
      expect(risks(old_sql, 'CREATE TABLE "t" (CHECK (true));')).to eq(['destructive: drops column a', 'destructive: drops column b'])
      expect(risks(old_sql, 'CREATE TABLE "t" () INHERITS (p);')).to be_empty
      expect(risks(old_sql, 'CREATE TABLE "t" OF kind (PRIMARY KEY (a));')).to be_empty
    end

    it 'flags a column that becomes a generated one: its values are gone' do
      expect(risks('CREATE TABLE t (a bigint, b bigint);', 'CREATE TABLE t (a bigint, b integer NOT NULL GENERATED ALWAYS AS (a * 2) STORED);'))
        .to eq(['destructive: makes column b a generated one: its values are lost'])
      expect(risks('CREATE TABLE t (a int, b int GENERATED ALWAYS AS (a * 2) STORED);', 'CREATE TABLE t (a int, b int GENERATED ALWAYS AS (a * 3) STORED);')).to be_empty
      expect(risks('CREATE TABLE t (a int, b int GENERATED ALWAYS AS (a * 2) STORED);', 'CREATE TABLE t (a int, b int);')).to be_empty
      expect(risks('CREATE TABLE t (a int);', 'CREATE TABLE t (a int GENERATED ALWAYS AS IDENTITY (START WITH 1));')).to be_empty
    end

    it 'does not flag a dropped generated column, nor a table that became a partition' do
      expect(risks('CREATE TABLE t (a int, b int GENERATED ALWAYS AS (a * 2) STORED);', 'CREATE TABLE t (a int);')).to be_empty
      expect(risks('CREATE TABLE t (a int);', 'CREATE TABLE t PARTITION OF p DEFAULT;')).to be_empty
    end

    it 'flags a uuid that becomes a number or a date, and the other way round: there is no conversion' do
      [%w[bigint uuid], %w[uuid integer], ['uuid', 'numeric(10,2)'], ['timestamp(6) without time zone', 'uuid']].each do |old_type, new_type|
        expect(column_risks(old_type, new_type)).to eq(["destructive: changes column c from #{old_type} to #{new_type}"]), "#{old_type} to #{new_type}"
      end
      expect(column_risks('bigserial', 'uuid')).to eq(['destructive: drops the default of column c and its sequence, with the current value', 'destructive: changes column c from bigserial to uuid'])
      [%w[text uuid], %w[uuid text], ['uuid', 'character varying(36)']].each { |old_type, new_type| expect(column_risks(old_type, new_type)).to eq([]) }
    end

    {
      'bigint' => 'integer', 'varchar(50)' => 'varchar(20)', 'text' => 'varchar(20)', 'varchar' => 'varchar(20)', 'varchar(20)' => 'char(10)',
      'numeric(10,2)' => 'numeric(8,2)', 'numeric' => 'numeric(8,2)', 'numeric(10,4)' => 'numeric(8,2)', 'numeric(10,2) NOT NULL' => 'integer NOT NULL',
      'double precision' => 'real', 'timestamp(6)' => 'timestamp(0)', 'timestamptz' => 'date', 'timestamp' => 'timestamp(3)',
      'varchar(50)[]' => 'varchar(20)[]', 'bit(8)' => 'bit(4)'
    }.each do |old_type, new_type|
      it "flags #{old_type} to #{new_type}, not the way back" do
        types = [old_type, new_type].map { |type| type.delete_suffix(' NOT NULL') }

        expect(column_risks(old_type, new_type)).to eq(["destructive: changes column c from #{types.join(' to ')}"])
        expect(column_risks(new_type, old_type)).to be_empty
      end
    end

    {
      'int unsigned' => 'int', 'int' => 'bigint unsigned', 'longtext' => 'text', 'text' => 'varchar(255)', 'datetime(6)' => 'datetime',
      "enum('a','b')" => "enum('a')", "enum('do not ship','done')" => "enum('do not ship')", "enum('--x','b')" => "enum('--x')",
      "enum('A','b')" => "enum('a','b')", "enum('it\\'s','b')" => "enum('it\\'d','b')", "enum('on  hold','on hold')" => "enum('on hold')", 'decimal(10,2)' => 'decimal(10,2) unsigned',
      'double' => 'double unsigned', 'mediumint(8)' => 'smallint(6)', 'varbinary(20)' => 'binary(10)'
    }.each do |old_type, new_type|
      it "flags #{old_type} to #{new_type} on MySQL" do
        expect(column_risks(old_type, new_type, dialect: :mysql)).to eq(["destructive: changes column c from #{old_type} to #{new_type}"])
      end
    end

    it 'reads columns past quotes, commas and parentheses in strings and comments' do
      old_sql = "CREATE TABLE t (a int, -- it's a, (comment\n b text DEFAULT 'x), y', /* c int, */ d int, e int);"

      expect(risks(old_sql, 'CREATE TABLE t (a int, e int);', dialect: :sqlite)).to eq(['destructive: drops column b', 'destructive: drops column d'])
      expect(risks("CREATE TABLE t (`a` varchar(9) DEFAULT 'it\\'s, (', `b` int, `c` int);", 'CREATE TABLE t (`a` int, `c` int);', dialect: :mysql))
        .to eq(['destructive: drops column `b`'])
    end

    it 'reads the options after a value that looks like a comment' do
      expect(risks("CREATE TABLE t (a text DEFAULT '--x', b text DEFAULT '/*');", "CREATE TABLE t (a text DEFAULT '--x' NOT NULL, b text DEFAULT '/*' NOT NULL);"))
        .to eq(['destructive: makes column a NOT NULL: fails if it holds a NULL', 'destructive: makes column b NOT NULL: fails if it holds a NULL'])
    end

    it 'knows a column from a table constraint by what the database reserves' do
      settings = 'CREATE TABLE settings (id INTEGER, key TEXT, period TEXT, like TEXT, index_x TEXT, UNIQUE (id));'

      expect(risks(settings, 'CREATE TABLE settings (id INTEGER, index_x TEXT);', dialect: :sqlite))
        .to eq(['destructive: drops column key', 'destructive: drops column period', 'destructive: drops column like'])
      expect(risks("CREATE TABLE t (\n  `a` int,\n  KEY `i` (`a`),\n  PERIOD FOR `p` (`b`, `c`)\n);", "CREATE TABLE t (\n  `a` int\n);", dialect: :mysql)).to be_empty
      expect(risks('CREATE TABLE t (a int, period text, EXCLUDE USING gist (a WITH =), LIKE o);', 'CREATE TABLE t (a int);'))
        .to eq(['destructive: drops column period'])
    end

    it 'compares column names without their quotes, and without their case where the database ignores it' do
      expect(risks('CREATE TABLE u ("a" int, `b` text, [c d] text);', 'CREATE TABLE u (a int, B text, "c d" text);', dialect: :sqlite)).to be_empty
      expect(risks('CREATE TABLE u (`a` int, `b` text);', 'CREATE TABLE u (`A` int, `b` text);', dialect: :mysql)).to be_empty
      expect(risks('CREATE TABLE u ("a" int, "b" text);', 'CREATE TABLE u (A int, "B" text);')).to eq(['destructive: drops column "b"'])
      expect(risks('CREATE TABLE u ("a" varchar(9));', 'CREATE TABLE u (a varchar(5));'))
        .to eq(['destructive: changes column "a" from varchar(9) to varchar(5)'])
    end

    it 'measures an exact number against the range and the digits of the new type' do
      lossless = { 'numeric(5,0)' => %w[bigint integer numeric(7,2)], 'numeric(18)' => %w[bigint], 'numeric(5,2)' => ['double precision', 'real'],
                   'numeric(15,2)' => ['double precision'], 'numeric(3,-2)' => %w[integer] }
      lossy = { 'numeric(5,0)' => %w[smallint], 'numeric(19,0)' => %w[bigint], 'numeric(5,1)' => %w[bigint], 'numeric' => ['bigint', 'double precision'],
                'numeric(16,2)' => ['double precision'], 'numeric(7,2)' => %w[real], 'numeric(3,-2)' => %w[smallint] }

      lossless.each { |old_type, new_types| new_types.each { |new_type| expect([old_type, new_type, column_risks(old_type, new_type)]).to eq([old_type, new_type, []]) } }
      lossy.each { |old_type, new_types| new_types.each { |new_type| expect(column_risks(old_type, new_type)).to eq(["destructive: changes column c from #{old_type} to #{new_type}"]) } }
      expect(column_risks('decimal(3,0) unsigned', 'smallint unsigned', dialect: :mysql)).to be_empty
      expect(column_risks('decimal(3,0)', 'smallint unsigned', dialect: :mysql)).to eq(['destructive: changes column c from decimal(3,0) to smallint unsigned'])
    end

    it 'does not judge a change it knows nothing about' do
      expect(column_risks('text', 'integer')).to be_empty
      expect(column_risks('jsonb', 'json')).to be_empty
      expect(column_risks('varchar(50)[]', 'varchar(20)')).to be_empty
      expect(column_risks('int unsigned', 'bigint', dialect: :mysql)).to be_empty
      expect(column_risks('int(11)', 'int', dialect: :mysql)).to be_empty
      expect(column_risks("enum('a')", "enum('a','b')", dialect: :mysql)).to be_empty
      expect(column_risks("enum('A')", "ENUM( 'A' )", dialect: :mysql)).to be_empty
      expect(column_risks('decimal(10,2) unsigned', 'decimal(12,2)', dialect: :mysql)).to be_empty
    end

    it 'does not flag types SQLite does not enforce' do
      expect(column_risks('varchar(50)', 'varchar(20)', dialect: :sqlite)).to be_empty
    end
  end

  describe BetterStructureSql::SchemaDiff::ObjectKey do
    it 'works as a Hash key' do
      first, second = ['CREATE TABLE "a" (id int);', 'create table if not exists a (id bigint);'].map { |sql| described_class.of(sql, :postgresql) }

      expect({ first => 1 }[second]).to eq(1)
      expect(first).to have_attributes(object_type: 'table', name: 'a', unknown?: false, migrations?: false)
    end

    it 'recognises the schema_migrations INSERT and unknown statements' do
      expect(described_class.of("INSERT INTO `schema_migrations` (version) VALUES
('1');", :mysql)).to be_migrations
      expect(described_class.of("GRANT ALL
  ON a TO b;", :postgresql)).to have_attributes(unknown?: true, name: 'GRANT ALL ON a TO b;')
    end

    it 'is named by a routine without its arguments and an index without its table' do
      function = described_class.of('CREATE FUNCTION add(a integer) RETURNS integer LANGUAGE sql AS $$ SELECT 1 $$;', :postgresql)
      index = described_class.of('CREATE INDEX i ON t (a);', :postgresql)

      expect([function.named?('add'), function.named?('add(a integer)'), function.named?('ad')]).to eq([true, true, false])
      expect([index.named?('i'), index.named?('i on t'), index.named?('t')]).to eq([true, true, false])
    end

    it 'is named without the quotes its name needs in SQL' do
      index = described_class.of('CREATE INDEX "by ""day""" ON t (a);', :postgresql)

      expect([index.named?('by "day"'), index.named?('"by ""day"""'), index.named?('by')]).to eq([true, true, false])
    end

    it 'names the views of newer MySQL versions' do
      ['MATERIALIZED SQL SECURITY INVOKER ', 'MATERIALIZED ', 'ALGORITHM = MERGE SQL SECURITY INVOKER JSON RELATIONAL DUALITY ', 'JSON RELATIONAL DUALITY '].each do |words|
        expect(described_class.of("CREATE OR REPLACE #{words}VIEW `v` AS SELECT 1;", :mysql)).to have_attributes(object_type: 'view', name: 'v'), words
      end
      expect(described_class.of('CREATE MATERIALIZED VIEW IF NOT EXISTS "v" AS SELECT 1;', :postgresql).object_type).to eq('materialized view')
    end

    it 'loads and works without Rails, ActiveRecord and ActiveSupport' do
      file = File.expand_path('../../lib/better_structure_sql/schema_diff.rb', __dir__)
      script = <<~RUBY
        require #{file.inspect}
        change = BetterStructureSql::SchemaDiff.new('CREATE TABLE a (b int);', 'CREATE TABLE a (b bigint);').changes.first
        abort 'ActiveSupport is loaded' if defined?(ActiveSupport)
        print change.name
      RUBY

      # Bundler's RUBYOPT would load gems of its own
      expect(IO.popen({ 'RUBYOPT' => nil }, [RbConfig.ruby, '-e', script], &:read)).to eq('a')
    end
  end

  describe BetterStructureSql::SchemaDiff::SessionBlock do
    it 'groups a statement with the SET statements around it, whatever the items are' do
      block = ["SET @saved_sql_mode = @@sql_mode, sql_mode = 'ANSI';", 'CREATE PROCEDURE `p`() SELECT 1;', 'SET sql_mode = @saved_sql_mode;']
      items = ['SET NAMES utf8mb4;', *block, 'SELECT 1;'].each_with_index.to_a

      expect(described_class.group(items, &:first)).to eq([[items[0]], items[1..3], [items[4]]])
    end

    it 'leaves a block alone that nothing closes' do
      items = ["SET @saved_a = @@a, a = '1';", 'SELECT 1;', "SET @saved_b = @@b, b = '1';", 'SELECT 2;', 'SET b = @saved_b;', "SET @saved_c = @@c, c = '1';", 'SELECT 3;']

      expect(described_class.group(items, &:itself)).to eq([items[0, 1], items[1, 1], items[2, 3], items[5, 1], items[6, 1]])
    end
  end

  describe BetterStructureSql::SchemaDiff::LineDiff do
    def rebuild(lines, *kinds)
      lines.select { |line| kinds.include?(line.kind) }.map(&:line)
    end

    # Length of the longest common subsequence: what a shortest script keeps
    def common_length(old_lines, new_lines)
      row = [0] * (new_lines.size + 1)
      old_lines.each do |old_line|
        previous = row
        row = [0]
        new_lines.each_with_index do |new_line, index|
          row << (old_line == new_line ? previous[index] + 1 : [previous[index + 1], row[index]].max)
        end
      end
      row.last
    end

    it 'rebuilds both texts from a shortest script, whatever they are' do
      random = Random.new(42)

      300.times do
        old_lines, new_lines = Array.new(2) { Array.new(random.rand(0..12)) { %w[a b c d].sample(random:) } }
        lines = described_class.new(old_lines, new_lines).lines

        expect(rebuild(lines, :context, :removed)).to eq(old_lines)
        expect(rebuild(lines, :context, :added)).to eq(new_lines)
        expect(rebuild(lines, :context).size).to eq(common_length(old_lines, new_lines))
      end
    end

    it 'reports the differing middle as replaced when the texts have too little in common' do
      old_lines = ['head', *(1..20_000).map { |number| "old #{number}" }, 'tail']
      new_lines = ['head', *(1..20_000).map { |number| "new #{number}" }, 'tail']

      kinds = described_class.new(old_lines, new_lines).lines.map(&:kind)

      expect(kinds.chunk_while { |left, right| left == right }.map { |run| [run.first, run.size] })
        .to eq([[:context, 1], [:removed, 20_000], [:added, 20_000], [:context, 1]])
    end
  end
end
