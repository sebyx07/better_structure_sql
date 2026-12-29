# frozen_string_literal: true

require 'spec_helper'
require 'timeout'
require 'better_structure_sql/schema_merge'

RSpec.describe BetterStructureSql::SchemaMerge do
  def merge(base, ours, theirs, **)
    described_class.new(base, ours, theirs, **)
  end

  def table(name, *lines)
    "CREATE TABLE IF NOT EXISTS \"#{name}\" (\n#{lines.map { |line| "  #{line}" }.join(",\n")}\n);"
  end

  def index(name, table, columns, kind = 'INDEX')
    "CREATE #{kind} \"#{name}\" ON \"#{table}\" USING btree (#{columns});"
  end

  def view(name, body)
    "CREATE OR REPLACE VIEW \"#{name}\" AS\n SELECT #{body};"
  end

  def function(name, arguments = '', body = '1')
    "CREATE OR REPLACE FUNCTION public.#{name}(#{arguments})\n RETURNS integer\n LANGUAGE sql\nAS $function$SELECT #{body}$function$;"
  end

  def foreign_key(name, table, column, target)
    "ALTER TABLE \"#{table}\" ADD CONSTRAINT \"#{name}\" FOREIGN KEY (#{column}) REFERENCES #{target};"
  end

  # Section kind => its statements in dump order, or a text to stand there
  def dump(spacing: true, **sections)
    sections.filter_map do |kind, statements|
      next "\n\n#{statements}" if statements.is_a?(String)

      BetterStructureSql::Section.new(kind:, statements: statements.map { |sql| BetterStructureSql::Statement.new(name: '', sql:) }).to_sql(spacing:) if statements.any?
    end.join.sub(/\A\n+/, '').concat("\n")
  end

  # Both directions: each branch is the current one once
  def expect_conflict(base, ours, theirs, *about)
    [[ours, theirs], [theirs, ours]].each do |sides|
      result = merge(base, *sides)

      expect(result.conflicts.map { |conflict| conflict[/\A[^:]+/] }).to match_array(about)
      expect(result.to_s).to include('<<<<<<< ours', '=======', '>>>>>>> theirs')
    end
  end

  describe 'everyday changes on two branches' do
    let(:schema) do
      {
        types: { 'mood' => %(CREATE TYPE "mood" AS ENUM ('ok');) },
        functions: { 'touch' => function('touch') },
        tables: { 'accounts' => ['"id" bigint NOT NULL', '"name" text'], 'users' => ['"id" bigint NOT NULL', '"email" text'] },
        keys: { 'accounts' => ['PRIMARY KEY ("id")'], 'users' => ['PRIMARY KEY ("id")'] },
        indexes: { %w[users index_users_on_email] => index('index_users_on_email', 'users', 'email') },
        foreign_keys: {},
        views: { 'emails' => view('emails', 'email FROM users') },
        versions: ['20260101000000']
      }
    end

    let(:changes) do
      {
        a_table: ->(schema) { add_table(schema, 'orders') },
        another_table: ->(schema) { add_table(schema, 'payments') },
        a_column: ->(schema) { schema[:tables]['users'] << '"age" integer' },
        another_column: ->(schema) { schema[:tables]['users'] << '"nickname" text' },
        a_column_of_another_table: ->(schema) { schema[:tables]['accounts'] << '"zone" text' },
        an_index: ->(schema) { schema[:indexes][%w[users index_users_on_id_and_email]] = index('index_users_on_id_and_email', 'users', 'id, email') },
        a_reference: ->(schema) { add_reference(schema, 'users', 'account_id', 'accounts') },
        another_reference: ->(schema) { add_reference(schema, 'users', 'inviter_id', 'users') },
        a_view: ->(schema) { schema[:views]['names'] = view('names', 'name FROM accounts') },
        a_function: ->(schema) { schema[:functions]['add_one'] = function('add_one', 'x integer', 'x + 1') },
        another_function: ->(schema) { schema[:functions]['total'] = function('total') },
        a_changed_function: ->(schema) { schema[:functions]['touch'] = function('touch', '', '2') },
        an_enum_with_a_column: lambda do |schema|
          schema[:types]['size'] = %(CREATE TYPE "size" AS ENUM ('s', 'm');)
          schema[:tables]['accounts'] << %("size" size DEFAULT 's'::size)
        end,
        a_label_of_an_enum: ->(schema) { schema[:types]['mood'] = %(CREATE TYPE "mood" AS ENUM ('bad', 'ok');) },
        a_column_of_that_enum: ->(schema) { schema[:tables]['accounts'] << '"mood" mood' },
        a_migration: ->(schema) { schema[:versions] << '20260201000000' },
        another_migration: ->(schema) { schema[:versions] << '20260301000000' }
      }
    end

    def add_table(schema, name)
      schema[:tables][name] = ['"id" bigint NOT NULL']
      schema[:keys][name] = ['PRIMARY KEY ("id")']
    end

    def add_reference(schema, table, column, target)
      schema[:tables][table] << "\"#{column}\" bigint"
      schema[:indexes][[table, "index_#{table}_on_#{column}"]] = index("index_#{table}_on_#{column}", table, column)
      schema[:foreign_keys][[table, "fk_#{column}"]] = foreign_key("fk_#{column}", table, column, "#{target}(id)")
    end

    def dump_after(*names)
      copy = Marshal.load(Marshal.dump(schema))
      names.each { |name| changes.fetch(name).call(copy) }
      tables = copy[:tables].sort.map { |name, columns| table(name, *columns, *copy[:keys][name]) }
      versions = "INSERT INTO \"schema_migrations\" (version) VALUES\n#{copy[:versions].sort.map { |version| "('#{version}')" }.join(",\n")}\nON CONFLICT DO NOTHING;"
      types, functions, indexes, foreign_keys, views = copy.values_at(:types, :functions, :indexes, :foreign_keys, :views).map { |list| list.sort.map(&:last) }

      dump(types:, functions:, tables:, indexes:, foreign_keys:, views:, migrations: [versions])
    end

    {
      'a table each' => [%i[a_table], %i[another_table]],
      'a column of the same table each' => [%i[a_column], %i[another_column]],
      'columns of different tables' => [%i[a_column], %i[a_column_of_another_table]],
      'a column and an index of the same table' => [%i[a_column], %i[an_index]],
      'a reference each' => [%i[a_reference], %i[another_reference]],
      'a reference and a column of the table it points to' => [%i[a_reference], %i[a_column_of_another_table]],
      'an index and a view' => [%i[an_index], %i[a_view]],
      'a column and a view' => [%i[a_column], %i[a_view]],
      'two functions' => [%i[a_function], %i[another_function]],
      'a new function and a changed one' => [%i[a_function], %i[a_changed_function]],
      'an enum with a column, and an unrelated table' => [%i[an_enum_with_a_column], %i[a_table]],
      'a new label of an enum and a column of that type' => [%i[a_label_of_an_enum], %i[a_column_of_that_enum]],
      'migrations that add to the same tables' => [%i[a_migration a_column a_column_of_another_table an_index a_table], %i[another_migration another_column a_reference another_table a_view]]
    }.each do |what, (ours, theirs)|
      it "merges #{what} into the dump of a database that has both" do
        [[ours, theirs], [theirs, ours]].each do |mine, others|
          result = merge(dump_after, dump_after(*mine), dump_after(*others))

          expect(result.conflicts).to eq([])
          expect(result.to_s).to eq(dump_after(*mine, *others))
        end
      end
    end
  end

  describe 'columns' do
    let(:base) { "#{table('t', '"id" int', '"a" int', '"b" int')}\n" }

    it 'stay where they were when one side renames them' do
      renamed = base.sub('"b"', '"x"')
      added = base.sub('"b" int', "\"b\" int,\n  \"c\" int")
      both = "#{table('t', '"id" int', '"a" int', '"x" int', '"c" int')}\n"

      expect([merge(base, renamed, added), merge(base, added, renamed)].map(&:to_s)).to eq([both, both])
      expect(merge(base, base.sub('"b"', '"y"'), base.sub('"a"', '"x"')).to_s).to eq("#{table('t', '"id" int', '"x" int', '"y" int')}\n")
    end

    it 'follow one side first when it dropped the last one and added it again' do
      again = "#{table('t', '"id" int', '"a" int', '"b" text', '"c" int')}\n"
      added = "#{table('t', '"id" int', '"a" int', '"b" int', '"d" int')}\n"

      expect(merge(base, added, again).to_s).to eq("#{table('t', '"id" int', '"a" int', '"b" text', '"c" int', '"d" int')}\n")
    end

    # A database runs all changes of one side before those of the other
    it 'follow the same side first in every table of the dump' do
      tables = ->(columns, others) { dump(tables: [table('a', '"id" int', *columns), table('t', '"id" int', *others)]) }
      start = tables[['"a" int'], ['"b" int']]
      ours = tables[['"a" int', '"x" int'], ['"b" int', '"x" int']]
      theirs = tables[['"a" int', '"y" int'], ['"y" int']]
      expected = tables[['"a" int', '"y" int', '"x" int'], ['"y" int', '"x" int']]

      expect([merge(start, ours, theirs), merge(start, theirs, ours)].map(&:to_s)).to eq([expected, expected])
    end

    it 'follow the side that had one of its own before the one both added' do
      with = ->(*columns) { "#{table('t', '"id" int', *columns)}\n" }
      ours = with['"both" int', '"x" int']
      theirs = with['"y" int', '"both" int']

      expect(merge(with[], ours, theirs).to_s).to eq(with['"y" int', '"both" int', '"x" int'])
      expect(merge(with[], ours, with['"both" int', '"y" int']).to_s).to eq(with['"both" int', '"x" int', '"y" int'])
      expect_conflict(with[], with['"x" int', '"both" int'], theirs, 'table t')
      expect_conflict(with[], with['"x" int', '"y" int'], with['"y" int', '"x" int'], 'table t')
    end

    it 'are a conflict when each side needs to be the first one, in one table or another' do
      tables = ->(columns, others) { dump(tables: [table('a', '"id" int', *columns), table('t', '"id" int', *others)]) }
      start = tables[['"a" int'], ['"b" int']]

      expect(merge(start, tables[['"x" int'], ['"b" int', '"x" int']], tables[['"a" int', '"y" int'], ['"y" int']]).conflicts.size).to eq(1)
    end

    it 'are a conflict when both sides change or rename the same one' do
      expect_conflict(base, base.sub('"b" int', '"b" text'), base.sub('"b" int', '"b" date'), 'table t')
      expect_conflict(base, base.sub('"b"', '"x"'), base.sub('"b"', '"y"'), 'table t')
    end

    it 'are a conflict when one side renames what the other one drops' do
      expect_conflict(base, base.sub('"b"', '"x"'), base.sub(",\n  \"b\" int", ''), 'table t')
    end

    it 'are a conflict when one side renames to a name the other one adds' do
      expect_conflict(base, base.sub('"b"', '"c"'), base.sub('"b" int', "\"b\" int,\n  \"c\" int"), 'table t')
    end

    it 'are a conflict when one side moved them and the other one adds some' do
      expect_conflict(base, "#{table('t', '"id" int', '"b" int', '"a" int')}\n", base.sub('"b" int', "\"b\" int,\n  \"c\" int"), 'table t')
    end

    it 'are a conflict when both sides put one in the same place between two others' do
      expect_conflict(base, base.sub('"a" int', "\"a\" int,\n  \"x\" int"), base.sub('"a" int', "\"a\" int,\n  \"y\" int"), 'table t')
    end

    it 'are a conflict when none is left, or none was there' do
      base = "#{table('t', '"a" int', '"b" int')}\n"

      expect_conflict(base, "#{table('t', '"a" int')}\n", "#{table('t', '"b" int')}\n", 'table t')
      expect_conflict(base, "#{table('t', '"a" int')}\n", "#{table('t', '"b" int', '"c" int')}\n", 'table t')
      expect_conflict("#{table('t', 'CHECK (true)')}\n", "#{table('t', '"a" int', 'CHECK (true)')}\n", "#{table('t', '"b" int', 'CHECK (true)')}\n", 'table t')
    end

    it 'may hold commas, quotes and parentheses in their defaults' do
      odd = "\"a\" text DEFAULT 'x'',\n  ''(y' CHECK ((a <> ','))"
      base = "#{table('t', odd)}\n"
      result = merge(base, base.sub("\n);", ",\n  \"b\" int\n);"), base.sub("\n);", ",\n  \"c\" int\n);"))

      expect(result.to_s).to eq("#{table('t', odd, '"b" int', '"c" int')}\n")
    end

    it 'merge in the one line SQLite stores a table in, and with its ADD COLUMN' do
      one_line = ->(name, *columns) { "PRAGMA foreign_keys = ON;\n\n-- Tables\n\nCREATE TABLE \"t\" (\"id\" integer PRIMARY KEY, \"#{name}\" text#{columns.join});\n" }
      several = ->(name, *columns) { "PRAGMA foreign_keys = ON;\n\n-- Tables\n\nCREATE TABLE t (\n  id integer,\n  #{name} text\n#{columns.join});\n" }

      [one_line, several].each do |sql|
        expect(merge(sql['name'], sql['name', ', "a" text'], sql['name', ', "b" text']).to_s).to eq(sql['name', ', "a" text', ', "b" text'])
      end
      expect(merge(one_line['name'], one_line['title'], one_line['name', ', "a" text']).to_s).to eq(one_line['title', ', "a" text'])
      # The line break is a part of what the database keeps
      expect_conflict(several['name'], several['title'], several['name', ', "a" text'], 'table t')
    end

    it 'are a conflict in a table with a comment somebody wrote' do
      base = "#{table('t', "-- the title\n  \"title\" text", '"id" bigint')}\n"

      expect_conflict(base, base.sub('bigint', 'integer'), base.sub('" text', '" varchar'), 'table t')
    end
  end

  describe 'constraints' do
    let(:base) { "#{table('t', '"a" int', '"b" int')}\n" }

    def with(*lines) = "#{table('t', '"a" int', '"b" int', *lines)}\n"

    it 'stand after the columns, the primary key first and the others by name' do
      check = ->(name) { "CONSTRAINT \"#{name}\" CHECK ((b > 0))" }

      expect(merge(base, with(check['k']), with('"c" int')).to_s).to eq(with('"c" int', check['k']))
      expect(merge(base, with(check['a']), with('PRIMARY KEY ("a")')).to_s).to eq(with('PRIMARY KEY ("a")', check['a']))
      expect(merge(base, with(check['z']), with(check['k'])).to_s).to eq(with(check['k'], check['z']))
    end

    it 'are a conflict when both sides add a primary key, whatever its name' do
      expect_conflict(base, with('PRIMARY KEY ("a")'), with('CONSTRAINT "key" PRIMARY KEY ("b")'), 'table t')
    end

    # It makes one constraint of them, and says nothing. A dump has the second one in a statement of its own
    it 'are a conflict when PostgreSQL would take the one of each side for the same key' do
      expect_conflict(base, with('CONSTRAINT "k" UNIQUE (a, "b c")'), with('CONSTRAINT "m" UNIQUE (a, "b c")'), 'table t')
      expect_conflict(base, with('PRIMARY KEY ("a")'), with('CONSTRAINT "m" UNIQUE NULLS NOT DISTINCT (a)'), 'table t')
      expect_conflict(base, with('CONSTRAINT "k" EXCLUDE USING gist (a WITH &&)'), with('CONSTRAINT "m" EXCLUDE USING gist (a WITH &&)'), 'table t')

      expect(merge(base, with('CONSTRAINT "k" UNIQUE (a, b)'), with('CONSTRAINT "m" UNIQUE (b, a)')).conflicts).to be_empty
      sqlite = ->(sql) { "PRAGMA foreign_keys = ON;\n\n#{sql}" }
      expect(merge(*[base, with('CONSTRAINT "k" UNIQUE (a)'), with('CONSTRAINT "m" UNIQUE (a)')].map(&sqlite)).conflicts).to be_empty
    end

    it 'are a conflict when one side renames what the other one drops' do
      check = ->(name) { "CONSTRAINT \"#{name}\" CHECK ((b > 0))" }

      expect_conflict(with(check['k'], check['m']), with(check['m'], check['z']), with(check['m']), 'table t')
    end

    it 'are a conflict when the options of the table changed in two ways' do
      base = "CREATE TABLE `t` (\n  `id` bigint\n) ENGINE=InnoDB;\n"

      expect_conflict(base, base.sub('InnoDB', 'MyISAM'), base.sub('InnoDB', 'Aria'), 'table t')
    end
  end

  # Every one of these loads or runs on its own side, and not together
  describe 'a name one side took away or changed' do
    let(:users) { table('users', '"id" bigint', '"email" varchar', '"name" varchar', 'CONSTRAINT "one_name" UNIQUE (name)') }
    let(:posts) { table('posts', '"id" bigint', '"author" varchar') }
    let(:base)  { { types: ["CREATE TYPE \"mood\" AS ENUM ('ok');"], functions: [function('f')], tables: [posts, users], views: [view('emails', 'email FROM users')] } }

    def changed(**sections) = dump(**base.merge(sections).sort_by { |kind, _| BetterStructureSql::Section::LAYOUT.keys.index(kind) }.to_h)

    # Any change of users.email that a view needs is one of the view, too
    def without_email = changed(tables: [posts, users.sub("  \"email\" varchar,\n", '')], views: [])

    {
      'an index on a dropped column' => ->(spec) { { indexes: [spec.index('i', 'users', 'email')] } },
      'a comment on it' => ->(_) { { comments: [%(COMMENT ON COLUMN "users"."email" IS 'Login';)] } },
      'a policy that reads it' => ->(_) { { policies: [%(CREATE POLICY "p" ON "public"."users"\n  USING ((email = 'x'::text));)] } },
      'a view on a view that showed it' => ->(spec) { { views: [spec.view('a', 'email FROM emails'), spec.view('emails', 'email FROM users')] } }
    }.each do |what, added|
      it "is a conflict for #{what}" do
        theirs = added.call(self)

        expect(merge(changed, without_email, changed(**theirs)).conflicts).to contain_exactly(match(/: the other side changed (?:users\.email|view emails)\z/))
        expect(merge(changed, changed(**theirs), without_email).conflicts.size).to eq(1)
      end
    end

    it 'is a conflict for everything about a renamed table' do
      renamed = changed(tables: [table('people', *users.lines[1..-2].map { |line| line.strip.chomp(',') }), posts], views: [view('emails', 'email FROM people')])

      expect_conflict(changed, renamed, changed(foreign_keys: [foreign_key('fk', 'posts', 'id', 'users(id)')]), 'foreign key fk on posts')
      expect_conflict(changed, renamed, changed(tables: [posts, users.sub("  \"email\" varchar,\n", "  \"email\" varchar,\n  \"x\" int,\n")]), 'table users')
    end

    it 'is a conflict for a generated column, which is part of the same table' do
      type = changed(tables: [posts, users.sub('"name" varchar', '"name" text')])
      generated = changed(tables: [posts, users.sub('"name" varchar', "\"name\" varchar,\n  \"upper\" text GENERATED ALWAYS AS (upper((name)::text)) STORED")])

      expect_conflict(changed, type, generated, 'table users')
    end

    it 'is a conflict for a check whose text depends on the type of the column' do
      type = changed(tables: [posts, users.sub('"name" varchar', '"name" text')])

      expect_conflict(changed, type, changed(indexes: [index('i', 'users', 'id) WHERE ((name)::text = 5')]), 'index i on users')
    end

    it 'is a conflict for a foreign key that needs a dropped unique constraint' do
      dropped = changed(tables: [posts, users.sub(",\n  CONSTRAINT \"one_name\" UNIQUE (name)", '')])

      expect_conflict(changed, dropped, changed(foreign_keys: [foreign_key('fk', 'posts', 'author', 'users(name)')]), 'foreign key fk on posts')
    end

    it 'is a conflict for a column of a changed type, and for what is built on that column' do
      renamed = changed(types: ["CREATE TYPE \"mood\" AS ENUM ('fine');"])

      expect_conflict(changed, renamed, changed(tables: [posts.sub("\n);", ",\n  \"m\" mood\n);"), users]), 'table posts')
    end

    it 'is a conflict for a column whose default calls a function that is gone' do
      expect_conflict(changed, changed(functions: []), changed(tables: [posts.sub("\n);", ",\n  \"n\" integer DEFAULT f()\n);"), users]), 'table posts')
    end

    it 'is a conflict for all new statements when an extension is gone: nobody knows what it provided' do
      base = dump(extensions: ['CREATE EXTENSION IF NOT EXISTS "pgcrypto";'])

      expect_conflict(base, "\n", "#{base}\n-- Tables\n\n#{table('t', '"id" uuid DEFAULT gen_random_uuid()')}\n", 'table t')
    end

    it 'is not one for what only reads a column that is now NOT NULL, or has another default' do
      required = changed(tables: [posts, users.sub('"name" varchar', %("name" varchar NOT NULL DEFAULT 'x'))])
      reading = { indexes: [index('i', 'users', 'name')], views: [view('emails', 'email FROM users'), view('names', 'name FROM users')] }

      expect(merge(changed, required, changed(**reading)).to_s)
        .to eq(changed(tables: [posts, users.sub('"name" varchar', %("name" varchar NOT NULL DEFAULT 'x'))], **reading))
      expect_conflict(changed, required, changed(tables: [posts, users.sub(",\n  CONSTRAINT", ",\n  PRIMARY KEY (\"name\"),\n  CONSTRAINT")]), 'table users')
    end

    it 'is a conflict for a call that may fit a second function of the name now' do
      one = function('f', 'a integer DEFAULT 1')

      expect_conflict(dump(functions: [one]), dump(functions: [one, function('f', "a text DEFAULT 'x'::text")]), dump(functions: [one], views: [view('v', 'f()')]), 'view v')
    end

    it 'is not one for those who call a function that has only another body' do
      call = table('posts', '"id" bigint DEFAULT f()', '"author" varchar')

      expect(merge(changed, changed(functions: [function('f', '', '2')]), changed(tables: [call, users])).to_s)
        .to eq(changed(functions: [function('f', '', '2')], tables: [call, users]))
    end
  end

  describe 'what both sides did alike' do
    let(:shared) { table('users', '"id" bigint', '"email" varchar(100)') }

    it 'goes together with whatever one of them did besides' do
      ours, theirs = %w[accounts zones].map { |name| [table(name, '"id" bigint'), shared].sort }

      expect(merge(dump(tables: [table('users', '"id" bigint', '"email" text')]), dump(tables: ours), dump(tables: theirs)).to_s).to eq(dump(tables: ours | theirs))
    end

    it 'does not hide that only one side changed what it uses' do
      users, changed = ['text', 'varchar(9)'].map { |type| table('users', '"id" bigint', %("email" #{type})) }
      views = [view('emails', 'email FROM users')]

      expect_conflict(dump(tables: [users]), dump(tables: [users], views:), dump(tables: [changed], views:), 'view emails')
    end

    it 'does not hide that a table is another one on one side' do
      old, new = %w[a b].map { |name| table('users', '"id" bigint', %("#{name}" text)) }
      renamed = [table('people', '"id" bigint', '"a" text'), new]

      expect_conflict(dump(tables: [old]), dump(tables: renamed), dump(tables: [new]), 'table users')
      expect(merge(dump(tables: [old]), dump(tables: renamed), dump(tables: renamed)).to_s).to eq(dump(tables: renamed))
    end

    it 'does not hide two different things of one name' do
      text = function('f', 'z text')

      expect_conflict("\n", dump(functions: [function('f', 'a integer'), text]), dump(functions: [function('f', 'b integer'), text]),
                      'function f(a integer)', 'function f(b integer)', 'function f(z text)')
    end
  end

  describe 'row level security' do
    let(:policies) { %w[a b].map { |name| %(CREATE POLICY "#{name}" ON "public"."users"\n  AS RESTRICTIVE\n  USING ((tenant = 1));) } }
    let(:users)    { [table('users', '"tenant" integer')] }

    it 'is a conflict when both sides changed it for one table: each may have kept the policy the other one dropped' do
      expect_conflict(dump(tables: users, policies:), dump(tables: users, policies: policies.first(1)), dump(tables: users, policies: policies.last(1)),
                      'policy a on users', 'policy b on users')
    end

    it 'counts the switches of the table, too' do
      %w[ENABLE FORCE].each do |switch|
        policies = ["ALTER TABLE \"public\".\"users\" #{switch} ROW LEVEL SECURITY;"]

        expect_conflict(dump(tables: users), dump(tables: users, policies:), dump(tables: users, policies: self.policies.first(1)),
                        "#{'forced ' if switch == 'FORCE'}row level security users", 'policy a on users')
      end
    end

    describe 'with functions in a policy' do
      let(:policy)    { %(CREATE POLICY "a" ON "public"."users"\n  USING ((SELECT public.gate()));) }
      let(:functions) { { 'one' => 'true', 'two' => 'true', 'gate' => 'public.one() AND public.two()' } }

      def schema(policies: [policy], views: [], tables: users, types: [], **changed)
        bodies = functions.merge(changed.transform_keys(&:to_s)).sort
        dump(types:, functions: bodies.map { |name, body| function(name, '', body).sub('integer', 'boolean') }, tables:, views:,
             policies: [*tables.map { |sql| "ALTER TABLE \"public\".#{sql[/"\w+"/]} ENABLE ROW LEVEL SECURITY;" }, *policies])
      end

      it 'is a conflict when one side adds the policy and the other one changes what it calls' do
        expect_conflict(schema(policies: []), schema(policies: [], gate: 'true'), schema, 'policy a on users', 'function gate()')
      end

      it 'is a conflict when each side changed another check, also behind a function between them' do
        expect_conflict(schema, schema(one: 'false'), schema(two: 'false'), 'function one()', 'function two()')
        functions['gate'] = 'public.inner_gate()'
        functions['inner_gate'] = 'public.one() AND public.two()'
        expect_conflict(schema, schema(one: 'false'), schema(two: 'false'), 'function one()', 'function two()')
      end

      it 'is a conflict when one side changed a view the policy reads, and the other one another policy' do
        reading = %(CREATE POLICY "b" ON "public"."users"\n  USING ((tenant IN ( SELECT mine.id FROM mine)));)
        one, two = %w[1 2].map { |id| [view('mine', "#{id} AS id")] }

        expect_conflict(schema(policies: [policy, reading], views: one), schema(policies: [policy, reading], views: two), schema(policies: [reading], views: one),
                        'view mine', 'policy a on users')
      end

      describe 'on several tables' do
        let(:tables) { [table('memberships', '"tenant" integer', '"team" integer'), table('teams', '"id" integer', '"tenant" integer'), *users] }
        let(:views)   { [%(CREATE OR REPLACE VIEW "mine" WITH (security_invoker=true) AS\n SELECT memberships.tenant FROM memberships;)] }
        let(:reading) { %(CREATE POLICY "b" ON "public"."users"\n  USING ((tenant IN ( SELECT mine.tenant FROM mine)));) }

        def guard(table) = %(CREATE POLICY "c" ON "public"."#{table}"\n  AS RESTRICTIVE\n  USING ((tenant = 1));)

        it 'is a conflict when each side drops a guard, one of them on a table that a policy of the other table reads' do
          versions = [[guard('memberships'), policy, reading], [guard('memberships'), reading], [policy, reading]]

          expect_conflict(*versions.map { |policies| schema(policies:, views:, tables:) }, 'policy c on memberships', 'policy a on users')
        end

        it 'follows the policies of the tables in between' do
          through = %(CREATE POLICY "d" ON "public"."memberships"\n  USING ((team IN ( SELECT teams.id FROM teams)));)
          versions = [[guard('teams'), policy, reading], [guard('teams'), reading], [policy, reading]]

          expect_conflict(*versions.map { |policies| schema(policies: [through, *policies], views:, tables:) }, 'policy c on teams', 'policy a on users')
        end
      end

      it 'is a conflict when one side changes a generated column that a policy reads, and the other one another policy' do
        with_column = ->(expression) { [table('users', '"tenant" integer', %("allowed" boolean GENERATED ALWAYS AS (#{expression}) STORED))] }
        reading = %(CREATE POLICY "b" ON "public"."users"\n  AS RESTRICTIVE\n  USING (allowed);)
        versions = [[[policy, reading], 'tenant = 1'], [[policy, reading], 'true'], [[reading], 'tenant = 1']]

        expect_conflict(*versions.map { |policies, expression| schema(policies:, tables: with_column[expression]) }, 'table users', 'policy a on users')

        # The policy does not name the function in the column
        versions = [[[policy, reading], 'true'], [[policy, reading], 'false'], [[reading], 'true']]
        expect_conflict(*versions.map { |policies, body| schema(policies:, tables: with_column['public.one()'], one: body) }, 'function one()', 'policy a on users')
      end

      it 'is a conflict when one side changes a column a policy compares without its name, and the other one another policy' do
        tables = lambda do |*columns|
          [table('memberships', '"tenant" integer', *columns), table('teams', '"tenant" integer', '"allowed" boolean', '"region" integer'), *users]
        end
        functions['gate'] = 'EXISTS (SELECT 1 FROM memberships NATURAL JOIN teams)'
        indirect = %(CREATE POLICY "b" ON "public"."users"\n  AS RESTRICTIVE\n  USING ((SELECT public.gate()));)
        generated = ->(expression) { %("allowed" boolean GENERATED ALWAYS AS (#{expression}) STORED) }

        [[[generated['tenant = 1']], [generated['true']]], [[], ['"region" integer DEFAULT 0']]].each do |before, after|
          versions = [[[policy, indirect], before], [[policy, indirect], after], [[indirect], before]]
          expect_conflict(*versions.map { |policies, columns| schema(policies:, tables: tables[*columns]) }, 'table memberships', 'policy a on users')
        end
      end

      it 'counts the types and dynamic calls of a policy, too' do
        reading = %(CREATE POLICY "b" ON "public"."users"\n  AS RESTRICTIVE\n  USING (((cardinality(enum_range(NULL::mood)) > 2) OR (tenant = 1)));)
        old, new = ["'sad', 'ok'", "'sad', 'ok', 'glad'"].map { |labels| ["CREATE TYPE \"mood\" AS ENUM (#{labels});"] }
        expect_conflict(schema(policies: [policy, reading], types: old), schema(policies: [policy, reading], types: new), schema(policies: [reading], types: old),
                        'type mood', 'policy a on users')

        # The type of a column the policy reads
        users = [table('users', '"tenant" integer', '"state" mood')]
        reading = %(CREATE POLICY "b" ON "public"."users"\n  AS RESTRICTIVE\n  USING (((cardinality(enum_range(state)) > 2) OR (tenant = 1)));)
        expect_conflict(schema(policies: [policy, reading], types: old, tables: users), schema(policies: [policy, reading], types: new, tables: users),
                        schema(policies: [reading], types: old, tables: users), 'type mood', 'policy a on users')
      end

      it 'takes a function with EXECUTE for one that uses everything' do
        run = "CREATE OR REPLACE FUNCTION public.run()\n RETURNS boolean\n LANGUAGE plpgsql\nAS $function$\nDECLARE result boolean;\n" \
              "BEGIN\n  EXECUTE format('SELECT public.%I()', current_setting('app.check')) INTO result;\n  RETURN result;\nEND\n$function$;"
        reading = %(CREATE POLICY "b" ON "public"."users"\n  AS RESTRICTIVE\n  USING ((SELECT public.run()));)
        with_run = lambda do |policies, label: 'ok', **changed|
          schema(policies:, types: ["CREATE TYPE \"mood\" AS ENUM ('#{label}');"], **changed).sub("\n\n-- Tables", "\n\n#{run}\n\n-- Tables")
        end
        both = [policy, reading]
        functions['gate'] = 'true'

        expect_conflict(with_run[both], with_run[both, one: 'false'], with_run[[reading]], 'function one()', 'policy a on users')
        expect_conflict(with_run[both], with_run[both, label: 'fine'], with_run[[reading]], 'type mood', 'policy a on users')
        expect_conflict(with_run[both], with_run[both, tables: [table('extra', '"id" integer'), *users]], with_run[[reading]], 'table extra', 'row level security extra', 'policy a on users')
      end

      it 'is not one when both sides work on other columns of a table with policies' do
        with = ->(*columns) { schema(tables: [table('users', '"tenant" integer', *columns)]) }
        columns = ['"color" integer', '"size" integer']

        expect(merge(with[*columns], with['"color" bigint', columns.last], with[columns.first, '"size" bigint']).to_s).to eq(with['"color" bigint', '"size" bigint'])
        expect(merge(with[], with[columns.first], with[columns.last]).to_s).to eq(with[*columns])
      end

      it 'is a conflict when one side adds a column to a table whose whole rows a policy reads, and the other one drops another policy' do
        whole = %(CREATE POLICY "b" ON "public"."users"\n  AS RESTRICTIVE\n  USING ((NOT (users.* IS NOT NULL)));)
        with_column = [table('users', '"tenant" integer', '"nothing" integer GENERATED ALWAYS AS (NULL::integer) STORED')]
        versions = [{ policies: [policy, whole] }, { policies: [policy, whole], tables: with_column }, { policies: [whole] }]

        expect_conflict(*versions.map { |change| schema(**change) }, 'table users', 'policy a on users')

        # Two new columns, each harmless without the other one
        tables = lambda do |*names|
          %w[teams users].map { |table| table(table, '"tenant" integer', *("\"#{table}_note\" text" if names.include?(table))) }
        end
        both = %(CREATE POLICY "b" ON "public"."users"\n  USING ((EXISTS ( SELECT 1\n   FROM teams\n  WHERE ((NOT (teams.* IS NOT NULL)) AND (NOT (users.* IS NOT NULL))))));)
        expect_conflict(*[[], %w[teams], %w[users]].map { |names| schema(policies: [both], tables: tables[*names]) }, 'table teams', 'table users')

        # The same in the text of a function
        bodies = ['NOT EXISTS (SELECT 1 FROM teams NATURAL JOIN users)', '(SELECT count(teams . *) FROM teams, users) = 0', 'EXISTS (SELECT * FROM teams EXCEPT SELECT * FROM users)']
        branches = [[], %w[teams], %w[users]]
        bodies.each do |body|
          functions['gate'] = body
          expect_conflict(*branches.map { |names| schema(tables: tables[*names]) }, 'table teams', 'table users')
        end
      end
    end

    it 'is not one for a new column, which no policy of the other side knows' do
      with_column = [users.first.sub("\n);", ",\n  \"twice\" integer GENERATED ALWAYS AS ((tenant * 2)) STORED\n);")]

      expect(merge(dump(tables: users), dump(tables: with_column), dump(tables: users, policies:)).to_s).to eq(dump(tables: with_column, policies:))
    end

    it 'is not one when both changed it alike, or for different tables' do
      other = policies.first.sub('users', 'accounts')

      expect(merge(dump(tables: users), dump(tables: users, policies:), dump(tables: users, policies:)).to_s).to eq(dump(tables: users, policies:))
      expect(merge(dump(tables: users), dump(tables: users, policies:), dump(tables: users, policies: [other])).to_s).to eq(dump(tables: users, policies: [other, *policies]))
    end
  end

  it 'is a conflict when each side dropped another one of two equal indexes: a foreign key may need one of them' do
    indexes = [index('a(x)', 'users', 'id', 'UNIQUE INDEX'), index('b', 'users', 'id', 'UNIQUE INDEX').sub('(id)', '(id) INCLUDE (email) NULLS NOT DISTINCT')]

    expect_conflict(dump(indexes:), dump(indexes: indexes.first(1)), dump(indexes: indexes.last(1)), 'index "a(x)" on users', 'index b on users')
    expect(merge(dump(indexes:), dump(indexes: indexes.first(1)), dump(indexes: indexes.first(1))).to_s).to eq(dump(indexes: indexes.first(1)))
  end

  describe 'an object under a new name' do
    it 'is a conflict when the other side renamed it, too' do
      expect_conflict("#{index('i', 't', 'a')}\n", "#{index('i1', 't', 'a')}\n", "#{index('i2', 't', 'a')}\n", 'index i1 on t', 'index i2 on t')
      expect_conflict("#{function('f', 'a integer')}\n", "#{function('f', 'a integer, b text')}\n", "#{function('f', 'a integer, b date')}\n",
                      'function f(a integer, b text)', 'function f(a integer, b date)')
    end

    it 'is a conflict when the other side dropped it' do
      other = table('zebras', '"id" int')
      base = "#{table('links', '"a" int')}\n\n#{other}\n"

      expect_conflict(base, "#{table('joins', '"a" int')}\n\n#{other}\n", "#{other}\n", 'table joins')
      expect_conflict("#{view('v', 1)}\n", "CREATE MATERIALIZED VIEW IF NOT EXISTS \"v\" AS\n SELECT 1;\n", "\n", 'materialized view v')
    end

    it 'is a conflict when it took the name of a dropped one' do
      base = "#{view('a', 1)}\n\n#{view('b', 2)}\n"

      expect_conflict(base, "#{view('b', 1)}\n", "#{view('b', 2)}\n", 'view b')
    end

    it 'is a conflict when a new table has the old name, and the other side changed the old one' do
      old = '"id" bigint'
      renamed = dump(tables: [table('a', old, '"x" text'), table('b', old)])

      expect_conflict(dump(tables: [table('a', old)]), renamed, dump(tables: [table('a', old, '"y" text')]), 'table a')
      expect_conflict(dump(tables: [table('a', old)]), renamed, dump(tables: [table('a', old)], views: [view('v', 'id FROM a')]), 'view v')
    end

    it 'does not take a default for a second primary key' do
      key = 'PRIMARY KEY ("id")'
      columns = ['"id" bigint', %("kind" text DEFAULT 'primary key')]
      sides = ['"a" text', %("b" text DEFAULT 'PRIMARY KEY')].map { |column| dump(tables: [table('t', *columns, column, key)]) }

      expect(merge(dump(tables: [table('t', *columns, key)]), *sides).to_s).to eq(dump(tables: [table('t', *columns, '"a" text', %("b" text DEFAULT 'PRIMARY KEY'), key)]))
    end

    it 'does not bring back an index the other side dropped from a renamed table' do
      base = "#{table('t', '"a" int')}\n\n#{index('i', 't', 'a')}\n"

      expect_conflict(base, "#{table('u', '"a" int')}\n\n#{index('i', 'u', 'a')}\n", "#{table('t', '"a" int')}\n", 'index i on u')
    end

    it 'is no question when both sides did the same' do
      base = "#{index('i', 't', 'a')}\n\n#{view('v', 1)}\n"
      renamed = base.sub('"i"', '"j"')

      expect(merge(base, renamed, renamed.sub('SELECT 1', 'SELECT 2')).to_s).to eq(renamed.sub('SELECT 1', 'SELECT 2'))
    end
  end

  # A dump does not name the sequence of a serial column, nor the one of an identity column when it has the usual name
  describe 'the sequence of a column' do
    let(:base) { dump(tables: [table('a', '"id" bigserial', '"x" int')]) }

    def dump(**sections) = super(sequences: [], **sections)

    it 'is a name like any other: the server would give the second one another' do
      [table('b', '"id" bigserial'), table('b', '"id" bigint NOT NULL GENERATED ALWAYS AS IDENTITY (START WITH 1)')].each do |new_table|
        ours = dump(tables: [table('a', '"id" bigserial', '"x" int'), new_table])
        theirs = dump(sequences: ['CREATE SEQUENCE IF NOT EXISTS "b_id_seq";'], tables: [table('a', '"id" bigserial', '"x" int')])

        expect_conflict(base, ours, theirs, 'table b', 'sequence b_id_seq')
      end
    end

    it 'is gone with the column, or with the serial type, for whoever uses it' do
      uses = [table('b', %q("n" bigint DEFAULT nextval('a_id_seq'::regclass)))]
      serial = table('a', '"id" bigserial', '"x" int')

      expect_conflict(base, dump(tables: [table('z', '"q" int')]), dump(tables: [serial, *uses]), 'table b')
      expect_conflict(base, dump(tables: [table('a', '"id" bigint NOT NULL', '"x" int')]), dump(tables: [serial, *uses]), 'table b')
    end

    { 'a serial' => 'bigserial', 'an identity' => 'bigint GENERATED BY DEFAULT AS IDENTITY' }.each do |kind, type|
      describe "that is #{kind} column" do
        def uses(sequence) = %("n" bigint DEFAULT nextval('#{sequence}'::regclass))

        it 'needs its table first, which the user of the sequence does not name' do
          owner = table('z', %("id" #{type}))
          other = %("id" #{type})
          base = dump(tables: [owner, table('a', uses('z_id_seq')), table('m', other)])
          ours = dump(tables: [owner, table('a', uses('z_id_seq')), table('m', other, uses('z_id_seq'))])

          # Without a table that needs it, z comes after m again
          expect_conflict(base, ours, dump(tables: [table('m', other), owner]), 'table m')
        end

        it 'is a conflict when two tables use the ones of each other, which one dump writes in another way' do
          base = dump(tables: [table('a', %("id" #{type})), table('b', %("id" #{type}))])
          ours = dump(tables: [table('b', %("id" #{type})), table('a', %("id" #{type}), uses('b_id_seq'))])
          theirs = dump(tables: [table('a', %("id" #{type})), table('b', %("id" #{type}), uses('a_id_seq'))])

          expect_conflict(base, ours, theirs, 'table b')
        end
      end
    end

    it 'is named in the conflict, together with who needs it and what to do' do
      uses = %q("n" bigint DEFAULT nextval('z_id_seq'::regclass))
      owner = table('z', '"id" bigserial')
      free = [table('a', '"n" bigint'), table('m', '"n" bigint'), owner]
      moved = [owner, table('a', uses), table('m', '"n" bigint')]
      advice = 'Take either side, migrate and dump again'

      changed = merge(dump(tables: moved), dump(tables: [owner, table('a', uses), table('m', uses)]), dump(tables: free))
      expect(changed.conflicts).to eq(["table m: it needs the sequence z_id_seq of table z and would stand before it. #{advice}"])

      function = function('f', '', "nextval('z_id_seq'::regclass)")
      spelled_out = "#{table('z', %q("id" bigint NOT NULL DEFAULT nextval('z_id_seq'::regclass)))}\n\nALTER SEQUENCE \"z_id_seq\" OWNED BY \"z\".\"id\";"
      sequences = [%(CREATE SEQUENCE IF NOT EXISTS "z_id_seq"\n  START WITH 1\n  MINVALUE 1\n  MAXVALUE 9223372036854775807;)]
      early = "#{dump(sequences:)}\n-- Functions\n\n#{function}\n\n#{dump(tables: [table('m', '"n" bigint DEFAULT f()'), spelled_out])}"
      unchanged = merge(dump(sequences:, tables: [table('m', '"n" bigint'), spelled_out], functions: [function]), early, dump(tables: [table('m', '"n" bigint'), owner], functions: [function]))
      expect(unchanged.conflicts).to eq(["table z: function f() needs its sequence z_id_seq and would stand before it. #{advice}"])
    end

    # PostgreSQL does not look into the body of a function that is a string, so such a function can come first
    it 'needs no table first for a statement that the other side has before the table' do
      user = function('f', '', "nextval('z_id_seq'::regclass)")
      tables = [table('z', '"id" bigserial')]
      theirs = "-- Functions\n\n#{user}\n\n#{dump(tables:)}"

      expect(merge(dump(tables:, functions: [user]), dump(tables: [table('a', '"id" bigserial'), *tables], functions: [user]), theirs).conflicts).to eq([])
    end

    it 'needs no table first when the other side creates it with a statement of its own' do
      ['z', 'Z Order'].each do |name|
        user = ->(table) { table(table, %("n" bigint DEFAULT nextval('"#{name}_id_seq"'::regclass))) }
        base = dump(tables: [table(name, '"id" bigserial'), user['a'], table('m', '"n" bigint')])
        ours = dump(tables: [table(name, '"id" bigserial'), user['a'], user['m']])
        sequence = %(CREATE SEQUENCE IF NOT EXISTS "#{name}_id_seq"\n  START WITH 100;)
        spelled_out = "#{table(name, %("id" bigint NOT NULL DEFAULT nextval('"#{name}_id_seq"'::regclass)))}\n\nALTER SEQUENCE \"#{name}_id_seq\" OWNED BY \"#{name}\".\"id\";"
        theirs = dump(sequences: [sequence], tables: [user['a'], table('m', '"n" bigint'), spelled_out])

        [[ours, theirs], [theirs, ours]].each do |sides|
          expect(merge(base, *sides).to_s).to eq(dump(sequences: [sequence], tables: [user['a'], user['m'], spelled_out]))
        end
      end
    end

    it 'is not gone with the table when a dump names it from now on' do
      sequence = %(CREATE SEQUENCE IF NOT EXISTS "a_id_seq"\n  START WITH 1;)
      renamed = dump(sequences: [sequence], tables: [table('c', %q("id" bigint NOT NULL DEFAULT nextval('a_id_seq'::regclass)), '"x" int')])
      uses = dump(tables: [table('a', '"id" bigserial', '"x" int')], comments: [%(COMMENT ON SEQUENCE "a_id_seq" IS 'x';)])

      expect(merge(base, renamed, uses).conflicts).to eq([])
    end

    # Another table uses it on one side, which is why a dump spells it out there. The other side took it from the column
    it 'does not get its column back from the side that only spells it out' do
      sequence = %(CREATE SEQUENCE IF NOT EXISTS "a_id_seq"\n  START WITH 1;)
      column = table('a', %q("id" bigint NOT NULL DEFAULT nextval('a_id_seq'::regclass)), '"x" int')
      owner = %(ALTER SEQUENCE "a_id_seq" OWNED BY "a"."id";)
      user = table('b', %q("n" bigint DEFAULT nextval('a_id_seq'::regclass)))

      expect_conflict(base, dump(sequences: [sequence], tables: [column]), dump(sequences: [sequence], tables: ["#{column}\n\n#{owner}", user]), 'sequence owner a_id_seq')
    end

    # The dump of a branch from before 1.0 has three statements for it
    describe 'when one side spells it out' do
      def spelled_out(name) = [%(CREATE SEQUENCE IF NOT EXISTS "#{name}_id_seq"\n  START WITH 1\n  MINVALUE 1\n  MAXVALUE 9223372036854775807;), %(ALTER SEQUENCE "#{name}_id_seq" OWNED BY "#{name}"."id";)]

      def old_dump(tables, indexes: [], sequences: tables.keys)
        parts = tables.map do |name, lines|
          sql = table(name, %("id" bigint NOT NULL DEFAULT nextval('#{name}_id_seq'::regclass)), *lines)
          sequences.include?(name) ? "#{sql}\n\n#{spelled_out(name).last}" : sql
        end
        dump(sequences: sequences.map { |name| spelled_out(name).first }, tables: parts, indexes:)
      end

      let(:old_base) { old_dump({ 'a' => ['"x" int'] }) }

      it 'merges what has nothing to do with it, into the form of the other side' do
        by_column = [old_dump({ 'a' => ['"x" int', '"y" int'] }), dump(tables: [table('a', '"id" bigserial', '"x" int', '"y" int')])]
        by_index = [old_dump({ 'a' => ['"x" int'] }, indexes: [index('i', 'a', 'id')]), dump(tables: [table('a', '"id" bigserial', '"x" int')], indexes: [index('i', 'a', 'id')])]

        [by_column, by_index].each do |theirs, merged|
          expect(merge(old_base, base, theirs).conflicts).to eq([])
          expect(merge(old_base, base, theirs).to_s).to eq(merged)
          expect(merge(old_base, theirs, base).to_s).to eq(merged)
        end
      end

      it 'keeps the form of a new table, whole' do
        theirs = old_dump({ 'a' => ['"x" int'], 'b' => ['"y" int'] })
        merged = merge(old_base, base, theirs)

        expect(merged.conflicts).to eq([])
        expect(merged.to_s.scan(/bigserial|b_id_seq|a_id_seq/)).to eq(%w[b_id_seq bigserial b_id_seq b_id_seq])
      end

      it 'is a conflict when that side uses the sequence somewhere else, which may load before the table' do
        theirs = old_dump({ '0' => [%q("n" bigint DEFAULT nextval('a_id_seq'::regclass))], 'a' => ['"x" int'] })
        described = "#{old_base}\n-- Comments\nCOMMENT ON SEQUENCE \"a_id_seq\" IS 'x';\n"

        expect_conflict(old_base, base, theirs, 'table 0')
        expect(merge(old_base, base, described).conflicts).to eq([])
      end

      # That side has the statement for the sequence in front of everything, and the merge drops it for the serial column
      it 'is a conflict when that side moves a user of the sequence before the table' do
        %w[b B-Order].each do |name|
          user = function('f', '', "nextval('\"#{name}_id_seq\"'::regclass)")
          new = ->(*added) { dump(tables: [table('a', '"id" bigserial', '"n" bigint'), table(name, '"id" bigserial'), *added], functions: [user]) }
          old = lambda do |default, first|
            sql = old_dump({ 'a' => [%("n" bigint#{default})], name => [] })
            first ? sql.sub('-- Tables', "-- Functions\n\n#{user}\n\n-- Tables") : "#{sql}\n-- Functions\n\n#{user}\n"
          end

          expect_conflict(old['', false], old[' DEFAULT f()', true], new[table('notes', '"id" bigserial')], "table #{name == 'b' ? 'b' : '"B-Order"'}")
        end
      end

      it 'is a conflict when that side changed something about the sequence' do
        faster = old_base.sub('START WITH 1', "START WITH 1\n  INCREMENT BY 5")
        unowned = old_base.sub(/\n\nALTER SEQUENCE[^;]*;/, '')

        expect_conflict(old_base, base, faster, 'sequence a_id_seq', 'table a')
        expect_conflict(old_base, base, unowned, 'sequence a_id_seq')
      end
    end
  end

  describe 'the same name on both sides' do
    it 'is a conflict where the database has one namespace' do
      expect_conflict("\n", "#{index('i', 't', 'a')}\n", "#{index('i', 'u', 'a')}\n", 'index i on t', 'index i on u')
      expect_conflict("\n", "#{table('a', '"id" int')}\n", "#{view('a', 1)}\n", 'table a', 'view a')
      expect_conflict("\n", "#{function('f', 'a integer')}\n", "#{function('f', 'b integer')}\n", 'function f(a integer)', 'function f(b integer)')
      expect_conflict("#{table('t', '"a" int')}\n", "#{table('t', '"a" int', 'CONSTRAINT "u" UNIQUE (a)')}\n", "#{table('t', '"a" int')}\n\n#{index('u', 't', 'a')}\n",
                      'table t', 'index u on t')
      expect_conflict("#{table('t', '"a" int')}\n", "#{table('t', '"a" int', 'CONSTRAINT "c" CHECK (a > 0)')}\n", "#{table('t', '"a" int')}\n\n#{foreign_key('c', 't', 'a', 'u(id)')}\n",
                      'table t', 'foreign key c on t')
    end

    it 'is a conflict for the named sequences of two identity columns' do
      one, other = %w[a b].map { |name| "#{table(name, '"id" int GENERATED ALWAYS AS IDENTITY (SEQUENCE NAME "shared")')}\n" }

      expect_conflict("\n", one, other, 'table a', 'table b')
    end

    it 'is a conflict for two columns of one table whose sequences have one name' do
      columns = %w[a' b].map { |name| %("#{name}" int GENERATED ALWAYS AS IDENTITY (SEQUENCE NAME "s'")) }

      expect_conflict(*[[], *columns.zip].map { |added| "#{table('t', '"id" int', *added)}\n" }, 'table t')
    end

    it 'is none for what a string says' do
      columns = %w[a b].map { |name| %("#{name}" text DEFAULT 'SEQUENCE NAME shared') }

      expect(merge(*[[], *columns.zip].map { |added| "#{table('t', '"id" int', *added)}\n" }).to_s).to eq("#{table('t', '"id" int', *columns)}\n")
    end

    it 'is none for a function whose name has no letters' do
      expect(merge("\n", "#{function('"!"')}\n", "#{table('t', '"id" int')}\n").conflicts).to eq([])
    end

    it 'is a conflict in MySQL also when it has other capitals' do
      expect_conflict("\n", "CREATE PROCEDURE `clean`()\nSELECT 1;\n", "CREATE PROCEDURE `Clean`()\nSELECT 2;\n", 'procedure clean', 'procedure Clean')
      expect_conflict("\n", "CREATE INDEX `i` ON `t` (`a`);\n", "CREATE INDEX `I` ON `t` (`b`);\n", 'index i on t', 'index I on t')
    end

    it 'is none for triggers of two tables, except in MySQL' do
      trigger = ->(name, table) { "CREATE TRIGGER \"#{name}\" BEFORE UPDATE ON \"#{table}\" FOR EACH ROW EXECUTE FUNCTION f();" }

      expect(merge("\n", "#{trigger['touch', 'a']}\n", "#{trigger['touch', 'b']}\n").to_s).to eq("#{trigger['touch', 'a']}\n\n#{trigger['touch', 'b']}\n")
      expect_conflict("\n", "CREATE TRIGGER `touch` BEFORE UPDATE ON `a` FOR EACH ROW SET NEW.x = 1;\n", "CREATE TRIGGER `touch` BEFORE UPDATE ON `b` FOR EACH ROW SET NEW.x = 1;\n",
                      'trigger touch on a', 'trigger touch on b')
    end
  end

  describe 'tables that inherit' do
    let(:logs) { "#{table('logs', '"id" bigint', '"at" date').delete_suffix(';')} PARTITION BY RANGE (at);" }
    let(:base) { dump(tables: [logs, table('users', '"id" bigint')]) }

    def partition(year) = "CREATE TABLE IF NOT EXISTS \"logs_#{year}\" PARTITION OF \"logs\" FOR VALUES FROM ('#{year}-01-01') TO ('#{year + 1}-01-01');"

    it 'are a conflict when each side adds a partition: they may overlap' do
      expect_conflict(base, base.sub(logs, "#{logs}\n\n#{partition(2026)}"), base.sub(logs, "#{logs}\n\n#{partition(2027)}"), 'table logs_2026', 'table logs_2027')
    end

    it 'are a conflict when one side changes the parent and the other one adds a child' do
      child = "#{table('old', '"at" date', '"id" bigint')}\n\nALTER TABLE ONLY \"logs\" ATTACH PARTITION \"old\" DEFAULT;"

      expect_conflict(base, base.sub('"at" date', "\"at\" date,\n  \"level\" int"), base.sub(logs, "#{logs}\n\n#{child}"), 'table logs', 'table old', 'partition old on logs')
    end

    it 'are a conflict when one side adds an index to the parent and the other one to a child: it may become a part of the first' do
      base = dump(tables: [logs, partition(2026)])
      with = ->(index) { dump(tables: [logs, partition(2026)], indexes: [index]) }

      expect_conflict(base, with[index('i', 'logs', 'id')], with[index('j', 'logs_2026', 'id')], 'index i on logs', 'index j on logs_2026')
      expect(merge(base, with[index('i', 'logs', 'id')], dump(tables: [logs, partition(2026), partition(2027)])).conflicts).to eq([])
    end

    it 'keep their parts with them' do
      settings = %(ALTER TABLE ONLY "logs" ALTER COLUMN "id" SET STATISTICS 5;)
      mails = table('mails', '"id" bigint')

      expect(merge(base, base.sub(logs, "#{logs}\n\n#{mails}"), base.sub(logs, "#{logs}\n\n#{partition(2026)}")).to_s).to eq(base.sub(logs, [logs, partition(2026), mails].join("\n\n")))
      expect(merge(base, base.sub(logs, "#{logs}\n\n#{partition(2026)}"), base.sub(logs, "#{logs}\n\n#{settings}")).to_s).to eq(base.sub(logs, [logs, settings, partition(2026)].join("\n\n")))
    end
  end

  describe 'the order of statements' do
    let(:base)      { "-- Views\n\n#{view('a_report', '1 AS x')}\n\n#{view('b_base', '2 AS x')}\n" }
    let(:reordered) { "-- Views\n\n#{view('b_base', '2 AS x')}\n\n#{view('a_report', 'x FROM b_base')}\n" }

    it 'follows the side that changed it: a view must stand after the one it reads' do
      ours = base.sub("-- Views\n\n", "-- Views\n\n#{view('a_first', '0 AS x')}\n\n")

      expected = "-- Views\n\n#{view('a_first', '0 AS x')}\n\n#{reordered.delete_prefix("-- Views\n\n")}"
      expect(merge(base, ours, reordered).to_s).to eq(expected)
      expect(merge(base, reordered, ours).to_s).to eq(expected)
    end

    it 'is a conflict when both sides changed it' do
      three = "#{base}\n#{view('c', '3 AS x')}\n"
      ours = "#{reordered}\n#{view('c', '3 AS x')}\n"
      theirs = "-- Views\n\n#{[view('c', '3 AS x'), view('a_report', '1 AS x'), view('b_base', '2 AS x')].join("\n\n")}\n"

      expect(merge(three, ours, theirs).conflicts).to eq(['the order of the statements changed on both sides'])
    end

    it 'is a conflict when a statement would stand before one it names' do
      views = ->(*list) { dump(views: list) }
      base = views[view('a', 1), view('b', 2), view('c', 3)]

      # Ours: a reads c. Theirs: c reads b
      expect_conflict(base, views[view('c', 3), view('a', '* FROM c'), view('b', 2)], views[view('a', 1), view('b', 2), view('c', '* FROM b')], 'view a', 'view c')

      # Ours: f needs a table now. Theirs: a table needs g, which stands after f
      base = dump(functions: [function('f')], tables: [table('t', '"id" int')])
      moved = dump(tables: [table('t', '"id" int')], functions: [function('f', '', 'count(*) FROM t')])
      added = dump(functions: [function('f'), function('g')], tables: [table('t', '"id" int'), table('u', '"id" int DEFAULT g()')])
      expect_conflict(base, moved, added, 'table u')
    end

    it 'does not move with a sequence whose table has a new name' do
      owner = ->(table) { %(ALTER SEQUENCE "users_id_seq" OWNED BY "#{table}"."id";) }
      base = [table('tags', '"id" int'), table('users', '"id" int'), owner['users']]
      renamed = [table('clients', '"id" int'), owner['clients'], table('tags', '"id" int')]
      index = [index('i', 'tags', 'id')]

      expect(merge(dump(tables: base), dump(tables: renamed), dump(tables: base, indexes: index)).to_s).to eq(dump(tables: renamed, indexes: index))
    end

    it 'puts a new statement behind the section before it, also when that has another order now' do
      views = [view('b_base', '2 AS x'), view('a_report', 'x FROM b_base')]
      free = [view('a_report', '1 AS x'), views.first]
      triggers = ['CREATE TRIGGER "t" BEFORE UPDATE ON "zoo" FOR EACH ROW EXECUTE FUNCTION touch();']
      migrations = [%(INSERT INTO "schema_migrations" (version) VALUES\n('1')\nON CONFLICT DO NOTHING;)]
      base = dump(views:, migrations:)

      [dump(views: free, migrations:), dump(views:, triggers:, migrations:)].permutation(2) do |ours, theirs|
        expect(merge(base, ours, theirs).to_s).to eq(dump(views: free, triggers:, migrations:))
      end
    end

    it 'puts what both sides added before what one side dropped from a later section' do
      base = { tables: [table('t', '"id" int')], views: [view('v', '1 AS x')] }
      ours = dump(tables: base[:tables], indexes: [index('i', 't', 'id')], triggers: [%(CREATE TRIGGER "b" AFTER INSERT ON "t" EXECUTE FUNCTION f();)])
      theirs = dump(tables: base[:tables], indexes: [index('i', 't', 'id')], views: base[:views], triggers: [%(CREATE TRIGGER "a" AFTER INSERT ON "t" EXECUTE FUNCTION f();)])
      expected = dump(tables: base[:tables], indexes: [index('i', 't', 'id')], triggers: %w[a b].map { |name| %(CREATE TRIGGER "#{name}" AFTER INSERT ON "t" EXECUTE FUNCTION f();) })

      expect([merge(dump(**base), ours, theirs), merge(dump(**base), theirs, ours)].map(&:to_s)).to eq([expected, expected])
    end

    it 'puts new statements where the dump has them' do
      base = { tables: [table('zoo', '"id" int')] }
      type = %(CREATE TYPE "z" AS ENUM ('a');)
      domain = 'CREATE DOMAIN "a" AS integer;'
      odd = table('zoo-keepers', '"id" int')

      expect(merge(dump(**base), dump(domains: [domain], **base), dump(types: [type], **base)).to_s).to eq(dump(types: [type], domains: [domain], **base))
      expect(merge(dump(**base), dump(tables: [*base[:tables], table('zoos', '"id" int')]), dump(tables: [*base[:tables], odd])).to_s)
        .to eq(dump(tables: [*base[:tables], odd, table('zoos', '"id" int')]))
    end

    it 'puts a function that needs a table between the indexes and the triggers' do
      triggers = %w[a zoo].map { |name| "CREATE TRIGGER \"touch\" BEFORE UPDATE ON \"#{name}\" FOR EACH ROW EXECUTE FUNCTION touch();" }
      base = { tables: [table('zoo', '"id" int')], triggers: triggers.last(1) }
      late = { tables: base[:tables], functions: [function('of_zoo', '', 'count(*) FROM zoo')] }

      expect(merge(dump(**base), dump(**late, **base), dump(tables: base[:tables], indexes: [index('i', 'zoo', 'id')], triggers:)).to_s)
        .to eq(dump(tables: base[:tables], indexes: [index('i', 'zoo', 'id')], functions: late[:functions], triggers:))
    end

    it 'has the comments on columns by table' do
      comment = ->(column) { %(COMMENT ON COLUMN "#{column.sub('.', '"."')}" IS 'x';) }

      expect(merge("\n", dump(comments: [comment['users.name']]), dump(comments: [comment['users.email'], comment['zoo.id']])).to_s)
        .to eq(dump(comments: %w[users.name users.email zoo.id].map(&comment)))
    end
  end

  describe 'schema_migrations' do
    def insert(*versions)
      "INSERT INTO \"schema_migrations\" (version) VALUES\n#{versions.map { |version| "('#{version}')" }.join(",\n")}\nON CONFLICT DO NOTHING;\n"
    end

    it 'is the union of what both sides added, without what either removed, in the order of time' do
      expect(merge(insert(1, 2, 3), insert(1, 3, 5), insert(1, 2, 3, 4)).to_s).to eq(insert(1, 3, 4, 5))
      expect(merge(insert(11, 12, 30), insert(11, 12, 30, 41), insert(11, 12, 23, 30)).to_s).to eq(insert(11, 12, 23, 30, 41))
    end

    # Dumps before 1.0 have one INSERT per 500 versions
    it 'takes a list in several INSERTs, or in another order, for the same set' do
      several = "#{insert(11, 12)}\n#{insert(30)}"
      one = insert(11, 12, 30)

      expect(merge(several, one, several).to_s).to eq(one)
      expect(merge(several, one, "#{insert(11, 12)}\n#{insert(30, 41)}").to_s).to eq(insert(11, 12, 30, 41))
      expect(merge(several, "#{insert(11, 12)}\n#{insert(30, 41)}", one).to_s).to eq(insert(11, 12, 30, 41))
      expect(merge(several, insert(12, 30), "#{insert(11, 12)}\n#{insert(30, 31)}").to_s).to eq(insert(12, 30, 31))
      expect(merge(several, several, several.sub("('30')", "('30'),\n('31')")).to_s).to eq("#{insert(11, 12)}\n#{insert(30, 31)}")
      expect(merge(one, insert(30, 11, 41, 12), insert(11, 12, 30, 50)).to_s).to eq(insert(11, 12, 30, 41, 50))
    end

    # In a directory the driver sees one file, and git may have merged another one wrongly without a conflict.
    # This list is what makes somebody look
    %w[000001 schema_migrations].each do |file|
      it "is a conflict in a schema directory when both sides ran migrations: #{file}.sql" do
        path = "db/structure/20_migrations/#{file}.sql"
        merged = merge(insert(11, 20), insert(11, 20, 31), insert(11, 20, 40), path:)

        expect(merged.conflicts).to eq(['both sides ran migrations, and git may have merged other files of this directory wrongly. Take either side, migrate and dump again'])
        expect(merged.to_s).to eq(insert(11, 20, 31).sub("('31')\n", "<<<<<<< ours\n('31')\n=======\n('40')\n>>>>>>> theirs\n"))
        expect(merge(insert(11, 20), insert(11, 20, 31), insert(11, 20, 31), path:).conflicts).to eq([])
        expect(merge(insert(11, 20), insert(11, 20, 31), "#{insert(11)}\n#{insert(20)}", path:).to_s).to eq(insert(11, 20, 31))
      end
    end

    it 'keeps the INSERT of MySQL and SQLite' do
      ["INSERT IGNORE INTO `schema_migrations` (version) VALUES\n('1')\n;", "PRAGMA foreign_keys = ON;\n\n-- Schema Migrations\nINSERT INTO \"schema_migrations\" (version) VALUES\n('1')\n;\n"].each do |base|
        merged = merge(base, base.sub("('1')", "('1'),\n('2')"), base.sub("('1')", "('1'),\n('3')"))

        expect(merged.to_s).to eq(base.sub("('1')", "('1'),\n('2'),\n('3')"))
      end
    end
  end

  describe 'MySQL' do
    def dump(*tables, indexes: [], foreign_keys: [])
      super(tables: tables.map { |name| table(name, '"id" bigint', '"account_id" bigint') }, indexes:, foreign_keys:).tr('"', '`')
    end

    it 'is a conflict when one side adds a foreign key and the other one an index that may make its own needless' do
      own = index('fk', 'users', 'account_id')
      key = foreign_key('fk', 'users', '`account_id`', '`accounts` (`id`)')

      expect_conflict(dump('users'), dump('users', indexes: [own], foreign_keys: [key]), dump('users', indexes: [index('i', 'users', 'account_id, id')]), 'foreign key fk on users')
      expect(merge(dump('users'), dump('users', indexes: [own], foreign_keys: [key]), dump('users', indexes: [index('i', 'users', 'created_at')])).conflicts).to eq([])
    end

    it 'is a conflict when one side drops the index and the other one makes its column AUTO_INCREMENT' do
      with_index = dump('t', indexes: [index('i', 't', 'id')])

      expect_conflict(with_index, with_index.sub('bigint', 'bigint AUTO_INCREMENT'), dump('t'), 'table t')
    end

    it 'is a conflict when each side put a column behind one that the other side dropped: neither can have run first' do
      tables = lambda do |t, u|
        "-- Tables\n\n#{{ t:, u: }.map { |name, columns| table(name, *columns.map { |column| "\"#{column}\" int" }) }.join("\n\n")}\n".tr('"', '`')
      end
      base = tables[%w[id a b], %w[id a b]]
      ours = tables[%w[id a x b], %w[id b]]
      theirs = tables[%w[id b], %w[id a y b]]

      expect([merge(base, ours, theirs), merge(base, theirs, ours)].map(&:conflicts)).to eq([['table t: both sides changed it'], ['table u: both sides changed it']])
      expect(merge(base, tables[%w[id a x b], %w[id a b]], tables[%w[id b], %w[id a b]]).to_s).to eq(tables[%w[id x b], %w[id a b]])
    end

    it 'is a conflict when both sides put a column first and one of them dropped another: either new one may be the first' do
      expect_conflict(*[%w[a b], %w[x a], %w[y a b]].map { |names| "#{table('t', *names.map { |name| "`#{name}` int" }).tr('"', '`')}\n" }, 'table t')
    end

    it 'is a conflict when each side renamed another column to the same name, and moved it' do
      expect_conflict(*[%w[id a b c], %w[id b c x], %w[id a c x]].map { |names| "#{table('t', *names.map { |name| "`#{name}` int" }).tr('"', '`')}\n" }, 'table t')
    end

    it 'is a conflict when each side dropped one of two indexes that a foreign key can use' do
      indexes = ['account_id', 'account_id, id'].each_with_index.map { |columns, number| index("i#{number}", 'users', columns) }
      foreign_keys = [foreign_key('fk', 'users', '`account_id`', '`accounts` (`id`)')]
      versions = [indexes, indexes.first(1), indexes.last(1)].map { |list| dump('accounts', 'users', indexes: list, foreign_keys:) }

      expect_conflict(*versions, 'index i0 on users', 'index i1 on users')
    end

    it 'keeps a routine together with the settings it was created under' do
      routine = lambda do |name, mode = 'ANSI_QUOTES'|
        "SET @saved_sql_mode = @@sql_mode, sql_mode = '#{mode}';\nCREATE PROCEDURE `#{name}`()\nBEGIN\n  SELECT 1;\nEND;\nSET sql_mode = @saved_sql_mode;"
      end
      dump = ->(*routines) { "-- Functions\n\n#{routines.join("\n\n")}\n" }

      merged = merge(dump[routine['b'], routine['d'], routine['e']], dump[routine['a'], routine['b'], routine['d'], routine['e']], dump[routine['b'], routine['e', '']])

      expect(merged.to_s).to eq(dump[routine['a'], routine['b'], routine['e', '']])
    end

    it 'is a conflict when the setting a new routine relies on goes away with the last other one' do
      procedure = ->(name) { "CREATE PROCEDURE `#{name}`()\nSELECT 1;" }
      setting = "SET collation_connection = 'utf8mb4_bin';\n\n-- Functions\n\n"
      result = merge("#{setting}#{procedure['m']}\n", "#{setting}#{procedure['a']}\n\n#{procedure['m']}\n", "\n")

      expect(result.conflicts).to eq(['procedure a: the other side changed setting collation_connection'])
    end
  end

  # Dumps before 1.0 have a statement for each key, later ones write them into the table
  describe 'the keys in a MySQL table' do
    def table(name, *) = "#{super.delete_suffix(';')} ENGINE=InnoDB;".tr('"', '`')

    let(:columns) { ['"id" bigint NOT NULL AUTO_INCREMENT', '"email" varchar(50)', '"account_id" bigint', 'PRIMARY KEY ("id")'] }
    let(:accounts)    { table('accounts', '"id" bigint', 'PRIMARY KEY ("id")') }
    let(:foreign_key) { 'CONSTRAINT "fk" FOREIGN KEY ("account_id") REFERENCES "accounts" ("id")' }

    def users(*keys, columns: self.columns) = "SET foreign_key_checks = 0;\n\n#{dump(tables: [accounts, table('users', *columns, *keys)])}"

    # As 0.4 wrote it
    def old_users(indexes: [], foreign_keys: [], columns: self.columns)
      dump(tables: [accounts, table('users', *columns)], indexes:, foreign_keys:)
    end

    it 'merge like the statements they were' do
      base = users('KEY "a" ("email")')
      merged = merge(base, users('KEY "a" ("email")', 'KEY "c" ("account_id")', foreign_key), users('KEY "a" ("email")', 'UNIQUE KEY "b" ("email")'))

      expect(merged.conflicts).to eq([])
      expect(merged.to_s).to eq(users('KEY "a" ("email")', 'UNIQUE KEY "b" ("email")', 'KEY "c" ("account_id")', foreign_key))
      expect(merge(base, users, users('KEY "a" ("email")', columns: [*columns[0, 3], '"age" int', columns.last])).to_s).to eq(users(columns: [*columns[0, 3], '"age" int', columns.last]))
    end

    # As in every other database. The servers compare names without case, and MySQL and MariaDB do it differently
    it 'stand in the order of the bytes of their names, like checks and views' do
      check = ->(name) { %(CONSTRAINT "#{name}" CHECK (("id" > 0))) }
      key = ->(name) { %(KEY "#{name}" ("email")) }
      sides = [%w[a], %w[B d]].map { |names| table('users', *columns, *[*names, 'c'].sort.map(&check), *[*names, 'k'].sort.map(&key)) }
      merged = merge(table('users', *columns, check['c'], key['k']), *sides, path: 'db/structure/05_tables/users.sql', header: '')
      names = merged.to_s.scan(/(?:CONSTRAINT|KEY) `(\w+)`/).flatten

      expect(merged.conflicts).to eq([])
      expect(names).to eq(%w[B a c d B a d k])

      views = %w[a B].map { |name| "SET foreign_key_checks = 0;\n\n#{dump(views: [view(name, '1')])}" }
      expect(merge("SET foreign_key_checks = 0;\n", *views).to_s.scan(/VIEW "(\w+)/).flatten).to eq(%w[B a])
    end

    # New ones fire behind those of the same table, timing and event, whatever their names are
    it 'have triggers in the order of the dump: by timing and event, then as they fire' do
      trigger = ->(name, moment) { "CREATE TRIGGER `#{name}` #{moment} ON `t` FOR EACH ROW SET @a = 1;" }
      kept = [trigger['m', 'BEFORE UPDATE'], trigger['before insert', 'AFTER INSERT']]
      ours = [kept[0], trigger['c', 'BEFORE UPDATE'], kept[1], trigger['a', 'AFTER DELETE']]
      theirs = [trigger['z', 'BEFORE INSERT'], *kept, trigger['b', 'AFTER UPDATE OR DELETE']]
      merged = merge(*[kept, ours, theirs].map { |triggers| "SET foreign_key_checks = 0;\n\n-- Triggers\n#{triggers.join("\n\n")}\n" })

      expect(merged.conflicts).to eq([])
      expect(merged.to_s.scan(/TRIGGER `([^`]+)`/).flatten).to eq(['z', 'm', 'c', 'before insert', 'b', 'a'])
    end

    it 'are a conflict of their own when both sides changed one, or one side dropped its column' do
      base = users('KEY "a" ("email")')

      expect_conflict(base, users('KEY "a" ("id")'), users('KEY "a" ("account_id")'), 'index a on users')
      expect_conflict(users, users(columns: columns.values_at(0, 1, 3)), users('KEY "c" ("account_id")'), 'index c on users')
      expect_conflict(users('KEY "a" ("email")', 'KEY "b" ("email")'), base, users('KEY "b" ("email")'), 'index a on users', 'index b on users')
      expect(merge(base, users('KEY "a" ("id")'), users('KEY "a" ("account_id")')).to_s).to include("-- Indexes\n<<<<<<< ours\nCREATE INDEX `a` ON `users` (`id`);\n=======\n")
    end

    # Without them MySQL refuses a table with an AUTO_INCREMENT column, whichever version a person picks
    it 'stand in both versions of a table that is in conflict' do
      versions = %w[int bigint text].map { |type| users('KEY "a" ("email")', columns: [*columns, "\"n\" #{type}"]) }
      merged = merge(*versions)

      expect(merged.conflicts).to eq(['table users: the other side changed users.n'])
      expect(merged.to_s.scan(/^  KEY `a` \(`email`\)\n\)|^CREATE INDEX/).size).to eq(2)
    end

    it 'stay in the file of the table in a directory' do
      files = [[], ['KEY "c" ("account_id")'], ['KEY "b" ("email")']].map { |keys| "#{table('users', *columns, 'KEY "a" ("email")', *keys)}\n" }
      merged = merge(*files, path: 'db/structure/05_tables/users.sql', header: "SET foreign_key_checks = 0;\n")

      expect(merged.conflicts).to eq([])
      expect(merged.to_s).to eq("#{table('users', *columns, 'KEY "a" ("email")', 'KEY "b" ("email")', 'KEY "c" ("account_id")')}\n")
    end

    # Its header does not switch the checks off, so a foreign key in a table could not refer to a later one
    it 'stay where they are when both dumps are from before 1.0' do
      counter = table('t', '"n" bigint AUTO_INCREMENT', 'KEY "n" ("n")')
      old = ->(*indexes) { dump(tables: [counter, table('users', *columns)], indexes: indexes.map { |name| %(CREATE INDEX "#{name}" ON "users" ("email");).tr('"', '`') }) }

      expect(merge(old['a'], old['a', 'b'], old['a', 'c']).to_s).to eq(old['a', 'b', 'c'])
    end

    # Whoever has not installed 1.0 yet writes the old form again. It has no use for the setting the tables need
    it 'keep the settings they need when a branch was dumped by the older version afterwards' do
      base = users('KEY "a" ("email")', foreign_key).sub("0;\n", "0;\nSET restrict_fk_on_non_standard_key = OFF;\n")
      ours = base.sub(',\n  CONSTRAINT', ",\n  KEY `c` (`account_id`),\n  CONSTRAINT")
      theirs = old_users(indexes: ['CREATE INDEX `a` ON `users` (`email`);'], columns: [*columns[0, 3], '"age" int', columns.last],
                         foreign_keys: ["SET @saved_x = @@x, x = 'OFF';\nALTER TABLE `users` ADD #{foreign_key.tr('"', '`')};\nSET x = @saved_x;"])

      [merge(base, ours, theirs), merge(base, theirs, ours)].each do |merged|
        expect(merged.conflicts).to eq([])
        expect(merged.to_s).to eq(ours.sub("  PRIMARY KEY (`id`),\n  KEY", "  `age` int,\n  PRIMARY KEY (`id`),\n  KEY"))
      end
      expect(merge(base, users, base).to_s).to eq(users)
    end

    it 'keep the one that stands in for the primary key in front, whatever an older version made of the order' do
      lines = ['"z" int NOT NULL', '"a" int NOT NULL']
      base = users('UNIQUE KEY "z" ("z")', 'UNIQUE KEY "a" ("a")', columns: lines)
      indexes = %w[a z].map { |name| %(CREATE UNIQUE INDEX "#{name}" ON "users" ("#{name}");).tr('"', '`') }
      theirs = old_users(indexes:, columns: [*lines, '"n" int'])

      [merge(base, users('UNIQUE KEY "z" ("z")', 'UNIQUE KEY "a" ("a")', 'KEY "b" ("a")', columns: lines), theirs), merge(base, base, theirs)].each do |merged|
        expect(merged.conflicts).to eq([])
        expect(merged.to_s.scan(/KEY `(\w+)`/).flatten.first(2)).to eq(%w[z a])
      end
    end

    it 'merge with the dump of a branch from before 1.0, into the table' do
      index = ->(name, column) { %(CREATE INDEX "#{name}" ON "users" ("#{column}");).tr('"', '`') }
      constraint = %(ALTER TABLE "users" ADD #{foreign_key};).tr('"', '`')
      old_base = old_users(indexes: [index['a', 'email']], foreign_keys: [constraint])
      ours = users('KEY "a" ("email")', foreign_key)
      theirs = old_users(indexes: [index['a', 'email'], index['b', 'id']], foreign_keys: [constraint], columns: [*columns[0, 3], '"age" int', columns.last])
      merged = users('KEY "a" ("email")', 'KEY "b" ("id")', foreign_key, columns: [*columns[0, 3], '"age" int', columns.last])

      [merge(old_base, ours, theirs), merge(old_base, theirs, ours)].each do |result|
        expect(result.conflicts).to eq([])
        expect(result.to_s).to eq(merged)
      end
      expect(merge(old_base, ours, old_users(indexes: [index['a', 'email']])).to_s).to eq(users('KEY "a" ("email")'))
      expect(merge(old_base, old_base, theirs).to_s).to eq(theirs)
    end
  end

  describe 'SQLite' do
    def dump(*tables) = "PRAGMA foreign_keys = ON;\n\n#{super(tables:)}"

    it 'is a conflict when one side drops the unique index a new foreign key of the other one needs' do
      parents = table('parents', '"code" text')
      index = 'CREATE UNIQUE INDEX "by_code" ON "parents" ("code");'
      base = "#{dump(parents).chomp}\n\n-- Indexes\n\n#{index}\n"

      expect_conflict(base, dump(parents), base.sub(parents, "#{table('children', '"code" text REFERENCES parents("code")')}\n\n#{parents}"), 'table children')
    end

    it 'is a conflict when each side dropped one of two indexes with the same columns, in any order' do
      with_index = ->(*indexes) { [dump(table('t', '"a" integer', '"b" integer')).chomp, *('-- Indexes' if indexes.any?), *indexes].join("\n\n").concat("\n") }
      one, other = ['a, b', 'b, a'].map { |columns| "CREATE UNIQUE INDEX \"by_#{columns[0]}\" ON \"t\" (#{columns});" }

      expect_conflict(with_index[one, other], with_index[one], with_index[other], 'index by_a on t', 'index by_b on t')
    end

    it 'is a conflict when each side makes another column the primary key' do
      expect_conflict(dump(table('t', '"a" integer', '"b" integer')), dump(table('t', '"a" integer PRIMARY KEY', '"b" integer')),
                      dump(table('t', '"a" integer', '"b" integer PRIMARY KEY')), 'table t')
    end

    it 'is a conflict when a new table refers to a primary key that is gone, without a name of a column' do
      expect_conflict(dump(table('parents', '"a" integer PRIMARY KEY', '"b" text')), dump(table('parents', '"a" integer', '"b" text')),
                      dump(table('children', '"parent" integer REFERENCES parents'), table('parents', '"a" integer PRIMARY KEY', '"b" text')), 'table children')
    end
  end

  describe 'the database' do
    it 'is known by the header of the dump, not by what a comment says' do
      header = "SET client_encoding = 'UTF8';\n\n"
      comment = "\n\n-- Comments\nCOMMENT ON TABLE \"t\" IS 'Run\nALTER TABLE `t`;\nPRAGMA x';\n"
      sql = ->(*functions) { "#{header}-- Functions\n\n#{functions.join("\n\n")}#{comment}" }
      one = function('f', 'a integer')
      two = function('f', 'b text')

      # Read as MySQL, both are the function f
      expect(merge(sql[one, two], sql[two], sql[one]).to_s).to eq("#{header}#{comment.strip}\n")
    end

    it 'is known by the header next to the directory of a file' do
      Dir.mktmpdir do |directory|
        procedure = ->(name) { "CREATE PROCEDURE #{name}()\nSELECT 'it\\'s; one';" }
        path = File.join(directory, '03_functions/000001.sql')
        File.write(File.join(directory, '_header.sql'), '')

        expect(described_class.for(path, "#{procedure['a']}\n", "#{procedure['a']}\n\n#{procedure['b']}\n", "#{procedure['a']}\n\n#{procedure['c']}\n").to_s)
          .to eq("#{%w[a b c].map(&procedure).join("\n\n")}\n")
      end
    end
  end

  describe 'the text around the statements' do
    it 'loses the title of a section with its last statement' do
      preamble = "SET default_tablespace = '';"
      tables = [table('t', '"id" int')]
      sequence = 'CREATE SEQUENCE IF NOT EXISTS "s";'
      base = dump(sequences: [sequence], preamble:, tables:)

      expect(merge(base, dump(sequences: [sequence], preamble:, tables:, indexes: [index('i', 't', 'id')]), dump(preamble:, tables:)).to_s)
        .to eq(dump(preamble:, tables:, indexes: [index('i', 't', 'id')]))
    end

    it 'is in conflict as a whole when only one side has the line breaks of Windows: a string may hold one' do
      base = dump(tables: [table('t', '"id" int')])
      ours = dump(tables: [table('s', '"id" int'), table('t', '"id" int')]).gsub("\n", "\r\n")
      theirs = dump(tables: [table('t', '"id" int', %("x" text DEFAULT 'a\nb'))])

      expect([merge(base, ours, theirs), merge(base, theirs, ours)].map(&:conflicts)).to all(eq(['only one side has the line breaks of Windows']))
      expect(merge(base, base.gsub("\n", "\r\n"), base).conflicts).to eq([])
    end

    it 'has no blank lines before the titles when the dumps have none' do
      sections = { tables: [table('t', '"id" int')], indexes: [index('i', 't', 'id')], views: [view('v', 1)] }
      dumps = [sections.slice(:tables), sections.slice(:tables, :indexes), sections.slice(:tables, :views)].map { |part| dump(spacing: false, **part) }

      expect(merge(*dumps).to_s).to eq(dump(spacing: false, **sections))
    end

    it 'keeps the line breaks of Windows, and those within a function' do
      base = dump(functions: [function('f', '', "1,\r\n2")], tables: [table('t', '"id" int')])
      versions = [base, "#{base}\n#{index('i', 't', 'id')}\n", base.sub('-- Tables', "-- Tables\n\n#{table('a', '"id" int')}")]
      merged = merge(*versions).to_s

      expect(merged).to include("1,\r\n2").and include("\n);\n")
      expect(merge(*versions.map { |sql| sql.gsub(/\r?\n/, "\r\n") }).to_s).to eq(merged.gsub(/\r?\n/, "\r\n"))
    end
  end

  describe 'the manifest' do
    def manifest(**settings) = "#{JSON.pretty_generate(version: '1.0', **settings)}\n"

    def merge(*) = described_class.for('db/schema/_manifest.json', *)

    let(:current) { manifest(file_layout: 'chunked') }

    # As dumps before 1.0 wrote it
    def with_counts(lines, **settings)
      manifest(total_files: 1, total_lines: lines, max_lines_per_file: 500, **settings, directories: { '05_tables' => { files: 1, lines: } })
    end

    it 'is a conflict when the manifest is JSON of another kind' do
      ['[1, 2]', '"text"', '3', 'null'].each do |json|
        merged = merge(manifest, manifest(file_layout: 'chunked'), "#{json}\n")

        expect(merged.conflicts).to eq(['it is not the manifest of a dump']), json
        expect(merged.to_s).to include('<<<<<<< ours', '=======', json, '>>>>>>> theirs')
      end
    end

    it 'never is a conflict for the counts of an older dump, which the next one leaves out' do
      expect(merge(with_counts(10), current, with_counts(12)).to_s).to eq(current)
      expect(merge(with_counts(10), with_counts(12), current).to_s).to eq(current)
      expect(merge(with_counts(10), with_counts(12), with_counts(14)).to_s).to eq(manifest)
      expect(merge('', current, current).to_s).to eq(current)
    end

    it 'takes a setting from the side that changed it' do
      expect(merge(current, current, manifest(file_layout: 'per_object')).to_s).to eq(manifest(file_layout: 'per_object'))
      expect(merge(current, manifest(file_layout: 'per_object'), current).conflicts).to be_empty
    end

    it 'is a conflict when both sides changed the settings, in different ways' do
      result = merge(manifest, current, manifest(file_layout: 'per_object'))

      expect(result.conflicts).to eq(['both sides changed the settings of the dump'])
      expect(result.to_s).to include("<<<<<<< ours\n  \"file_layout\": \"chunked\"\n=======\n  \"file_layout\": \"per_object\"\n>>>>>>> theirs\n")
    end
  end

  # What a cut off file lacks looks as if that branch had removed it
  describe 'a damaged dump' do
    let(:complete) do
      { postgresql: "#{table('t', '"a" int')}\n\n#{function('f')}\n\nCOMMENT ON TABLE t IS 'a; b';\n",
        mysql: "CREATE TABLE `t` (\n  `a` int\n);\n\nCREATE PROCEDURE `p`()\nBEGIN\n  SELECT 1;\n  SELECT 2;\nEND;\n\nCREATE TABLE `u` (\n  `a` int\n);\n",
        sqlite: "PRAGMA foreign_keys = ON;\n\nCREATE TABLE \"t\" (\"a\" int);\n\nCREATE TRIGGER x AFTER INSERT ON t BEGIN SELECT 1; SELECT 2; END;\n" }
    end

    it 'is a conflict wherever it is cut off within a statement' do
      complete.each_value do |sql|
        ends = described_class::Dump.new(sql, dialect: described_class::Dump.dialect_of(nil, [sql]), path: 'structure.sql').entries.map { |entry| sql.index(entry.text) + entry.text.size }
        inside = (1...sql.rstrip.size).reject { |position| ends.include?(sql[0, position].rstrip.size) || sql[0, position].strip.empty? }
        silent = inside.reject { |position| [[sql, sql[0, position]], [sql[0, position], sql]].all? { |sides| merge(sql, *sides).conflicts.any? } }

        expect(silent.map { |position| sql[0, position] }).to eq([])
      end
    end

    it 'is a conflict when it has no list of migrations any more, which is the end of a dump' do
      base = "#{table('t', '"a" int')}\n\n#{table('u', '"a" int')}\n\n-- Schema Migrations\nINSERT INTO \"schema_migrations\" (version) VALUES\n('1')\nON CONFLICT DO NOTHING;\n"
      cut = "#{table('t', '"a" int')}\n"

      [[base, cut], [cut, base], [base.sub("('1')", "('1'),\n('2')"), cut]].each do |sides|
        expect(merge(base, *sides).conflicts).to eq(['only one side has the list of migrations: the dump of the other one may be cut off'])
      end
      expect(merge(cut, base, base.sub("'1'", "'2'")).to_s).to include("('1'),\n('2')\n")
    end

    it 'is a conflict with the markers of an earlier one in it, wherever they stand' do
      marked = [
        table('t', '"a" int', "\"b\" int\n<<<<<<< HEAD", "\"c\" int\n=======", "\"d\" int\n>>>>>>> topic"),
        "#{table('t', '"a" int')}\n\n#{function('f').sub('SELECT 1', "\n<<<<<<< ours\nSELECT 1\n=======\nSELECT 2\n>>>>>>> theirs\n")}",
        "#{table('t', '"a" int')}\n\n<<<<<<< ours\n#{function('f')}\n=======\n>>>>>>> theirs"
      ]
      base = "#{table('t', '"a" int')}\n"

      marked.flat_map { |sql| [sql, sql.gsub("\n", "\r\n")] }.each do |sql|
        [[base, "#{sql}\n", base], [base, base, "#{sql}\n"], ["#{sql}\n", base, base]].each do |versions|
          expect(merge(*versions).conflicts).to eq(['it still has the markers of an earlier conflict'])
        end
      end
    end

    it 'takes a line of a string, a name or a function that looks like a marker for what it is' do
      quoting = [
        function('f').sub('SELECT 1', "SELECT '\n>>>>>>> forwarded message\n<<<<<<< HEAD\n'"),
        "COMMENT ON TABLE \"t\" IS 'see\n<<<<<<< HEAD\nTitle\n=======\nabove';", "CREATE VIEW \"\n<<<<<<< v\" AS\nSELECT 1;"
      ].map { |sql| "#{table('t', '"a" int')}\n\n#{sql}\n" }

      quoting.flat_map { |sql| [sql, sql.gsub("\n", "\r\n")] }.each do |sql|
        merged = merge(sql, sql.sub('"a" int', '"a" bigint'), sql)

        expect(merged.conflicts).to eq([])
        expect(merged.to_s).to eq(sql.sub('"a" int', '"a" bigint'))
      end
    end

    it 'is a conflict when the manifest is no JSON' do
      result = described_class.for('db/schema/_manifest.json', "{}\n", "{\n  \"a\": 1\n}\n", "{\n  \"a\": 2,\n")

      expect(result.conflicts).to eq(['it is not valid JSON'])
      expect(result.to_s).to include('<<<<<<< ours', '"a": 1', '=======', '"a": 2', '>>>>>>> theirs')
    end
  end

  describe 'what is not part of a dump' do
    it 'is a conflict: comments written by hand would be lost' do
      base = "-- Why this exists\nCREATE INDEX \"a\" ON \"t\" (x);\n"
      result = merge(base, base.sub('(x)', '(y)'), base.sub('Why', 'Reason'))

      expect(result.conflicts).to eq(['text between the statements: -- Why this exists'])
      expect(result.to_s).to include('-- Why this exists', '-- Reason this exists')
    end

    it 'is a conflict: a statement of an unknown kind' do
      result = merge("VACUUM FULL;\n", "VACUUM FULL;\nSELECT 1;\n", "VACUUM FULL;\nSELECT 2;\n")

      expect(result.conflicts).to eq(['a statement of an unknown kind: VACUUM FULL;'])
      expect(result.to_s).to eq("VACUUM FULL;\n<<<<<<< ours\nSELECT 1;\n=======\nSELECT 2;\n>>>>>>> theirs\n")
    end
  end

  describe 'files of a directory' do
    let(:comment) { '-- Generated by better_structure_sql. The next dump overwrites changes made here.' }

    it 'keep the comment that says who wrote them, whichever statement comes first' do
      index = ->(*names) { [comment, *names.map { |name| "CREATE INDEX \"#{name}\" ON \"users\" (#{name});" }, ''].join("\n\n").chomp }

      merged = described_class.for('db/schema/06_indexes/users.sql', index['a', 'b'], index['a', 'b', 'c'], index['b'])

      expect(merged.to_s).to eq(index['b', 'c'])
    end

    it 'keep the parts of a table with it, although they have no titles' do
      owner = %(ALTER SEQUENCE "s" OWNED BY "a"."id";)
      file = ->(*statements) { "#{statements.join("\n\n")}\n" }
      a = table('a', '"id" int')
      b = table('b', '"id" int')

      expect(described_class.for('db/schema/05_tables/000001.sql', file[a], file[a, b], file[a, owner]).to_s).to eq(file[a, owner, b])
    end

    it 'are read as the database that wrote them, also without a header' do
      trigger = ->(name) { "CREATE TRIGGER \"#{name}\" AFTER INSERT ON \"t\"\nBEGIN\n  UPDATE t SET x = 1;\n  SELECT 1;\nEND;" }
      base = "#{trigger['m']}\n"

      merged = described_class.for('db/schema/09_triggers/000001.sql', base, "#{trigger['a']}\n\n#{base}", "#{base}\n#{trigger['z']}\n")

      expect(merged.conflicts).to be_empty
      expect(merged.to_s).to eq("#{trigger['a']}\n\n#{trigger['m']}\n\n#{trigger['z']}\n")
    end

    it 'are read as MySQL also when the code in them has no backticks' do
      sql = <<~SQL
        SET @saved_sql_mode = @@sql_mode, sql_mode = 'ANSI_QUOTES,NO_BACKSLASH_ESCAPES';
        CREATE PROCEDURE "p"()
        BEGIN
          DECLARE a VARCHAR(10) DEFAULT 'C:\\';
          SELECT a;
        END;
        SET sql_mode = @saved_sql_mode;
      SQL

      expect(described_class.for('db/schema/03_functions/p.sql', sql, sql, sql).to_s).to eq(sql)
    end
  end

  it 'reads statements, not lines: a function body holding semicolons and blank lines is one object' do
    function = "CREATE OR REPLACE FUNCTION public.f()\n RETURNS void\nAS $function$\nBEGIN\n\n  PERFORM 1;\nEND $function$;"
    base = "-- Functions\n\n#{function}\n"
    theirs = base.sub('PERFORM 1', 'PERFORM 2')

    expect(merge(base, "#{base.chomp}\n\n#{function.sub('.f()', '.g()')}\n", theirs).to_s)
      .to eq("#{theirs.chomp}\n\n#{function.sub('.f()', '.g()')}\n")
  end

  it 'keeps a statement of both sides behind the new one it reads, or says so' do
    base = dump(views: [view('b', '1')])
    ours = dump(views: [view('b', '1'), view('z', '2')])
    theirs = dump(views: [view('z', '2'), view('b', 'x FROM z')])

    expect(merge(base, ours, theirs).conflicts).to eq(['view b: it needs view z and would stand before it. Take either side, migrate and dump again'])
    expect(merge(base, theirs, ours).to_s).to eq(theirs)
  end

  # Not the time that passes, which on a busy machine says little about the code
  def cpu_seconds
    clock = -> { Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) }
    start = clock.call
    yield
    clock.call - start
  end

  it 'takes time in proportion to the size of the dump, whatever changed' do
    dump = ->(names) { dump(tables: names.map { |name| table(name, '"id" bigint', '"name" text') }, indexes: names.map { |name| index("i_#{name}", name, 'id') }) }
    names = Array.new(1000) { |number| "t#{number.to_s.rjust(4, '0')}" }
    kept = names.drop(300)

    # Comparing every table that is gone with every new one took minutes
    sides = %w[a b].map { |side| dump[Array.new(300) { |number| "#{side}#{number}" }.sort + kept] }
    expect(cpu_seconds { merge(dump[names], *sides) }).to be < 30
  end

  it 'takes time in proportion to the number of partitions' do
    parent = "CREATE TABLE IF NOT EXISTS \"p\" (\n  \"id\" bigint\n) PARTITION BY RANGE (id);"
    partitions = Array.new(4000) { |number| "CREATE TABLE IF NOT EXISTS \"p_#{number.to_s.rjust(4, '0')}\" PARTITION OF \"p\" FOR VALUES FROM (#{number}) TO (#{number + 1});" }
    dumps = [[], %w[a], %w[b]].map { |names| dump(tables: [*names.map { |name| table(name, '"id" bigint') }, parent, *partitions]) }

    # Walking all partitions known so far for every one took minutes
    expect(cpu_seconds { expect(merge(*dumps).conflicts).to eq([]) }).to be < 30
  end
end
