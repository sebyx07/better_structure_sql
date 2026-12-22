# frozen_string_literal: true

require_relative 'dice'
require_relative 'model'

module SchemaFuzzer
  # Random SQLite schema
  #
  # SQLite keeps the text of every statement, so quoting style, comments and
  # layout are part of the schema a dump has to preserve.
  class SqliteSchema
    ACTIONS = { table: 6, table_as: 1, virtual_table: 1, index: 6, view: 5, trigger: 5, add_column: 2, drop_column: 1, rename: 2, pragma: 1, analyze: 1 }.freeze
    ACTION_POOL = ACTIONS.flat_map { |action, weight| [action] * weight }.freeze

    TYPES = ['INTEGER', 'text', 'varchar(255)', 'DECIMAL(10, 2)', 'BLOB', 'REAL', '', 'bigint unsigned', 'datetime(6)', '"weird type"', 'boolean', 'JSON'].freeze
    STRICT_TYPES = %w[INTEGER TEXT BLOB REAL ANY INT].freeze
    DEFAULTS = [
      '0', '-1', '+1.5e3', "'it''s; -- x'", "''", 'NULL', 'TRUE', 'CURRENT_TIMESTAMP', "(datetime('now', '+1 day'))", "x'ff00'", '(1 + 2)', "('a' || char(10))",
      "'multi\n\n\nline   \n'", "'-- Tables\n'", '(random())', "'nextval('", "'CURRENT_TIMESTAMP'"
    ].freeze
    NOISE = ['', '', '', '', ' ', "\n", "\n\n\n", "   \n", "\t", " /* it's ; \" */ ", " -- it's; a \"comment\n", " -- Tables\n", "\r\n", "\n-- CHECK (x\n"].freeze
    CONFLICTS = ['', '', '', ' ON CONFLICT REPLACE', ' ON CONFLICT IGNORE'].freeze
    REFERENCE_ACTIONS = ['', ' ON DELETE CASCADE', ' ON UPDATE SET NULL', ' ON DELETE SET DEFAULT ON UPDATE CASCADE', ' DEFERRABLE INITIALLY DEFERRED', ' MATCH FULL'].freeze

    attr_reader :statements, :rejections

    # @yieldparam sql [String] Statement to execute
    # @yieldreturn [String, nil] SQLite's error when it rejects the statement
    def initialize(seed, size: nil, &execute)
      @dice = Dice.new(seed, fold_case: true)
      @size = size
      @execute = execute
      @statements = []
      @rejections = []
      @relations = []
    end

    # @return [Array<Statement>] The accepted statements
    def generate
      plain_table
      table
      (@size || dice.between(4, 30)).times { send(dice.pick(ACTION_POOL)) }
      statements
    end

    # SQLite keeps the text of every statement, so no spelling needs a judge
    def generate_judged = statements

    private

    attr_reader :dice

    def add(head, parts = [], tail = '')
      statement = Statement.new(head:, parts:, tail:)
      error = @execute.call(statement.to_s)
      error ? rejections << [statement.to_s, error] : statements << statement
      error.nil?
    end

    # An identifier in one of the four notations SQLite accepts
    def quote(name)
      case dice.between(1, 10)
      when 1 then "`#{name.gsub('`', '``')}`"
      when 2 then name.include?(']') ? plain_quote(name) : "[#{name}]"
      when 3 then name.match?(/\A[a-z_][a-z_0-9]*\z/i) && Dice::RESERVED.exclude?(name) ? name : plain_quote(name)
      else plain_quote(name)
      end
    end

    def plain_quote(name) = %("#{name.gsub('"', '""')}")

    def noise = dice.pick(NOISE)

    def literal(value) = "'#{value.gsub("'", "''")}'"

    def relations(*kinds) = @relations.select { |relation| kinds.include?(relation.kind) }

    # Always accepted, so that every action finds a table
    def plain_table
      name = dice.name(:relation)
      columns = Array.new(2) { Column.new(dice.name(name)) }
      add("CREATE TABLE #{plain_quote(name)} (", columns.map { |column| "#{plain_quote(column.name)} TEXT" }, ')')
      @relations << Relation.new(name, :table, columns, [])
    end

    def table
      name = dice.name(:relation)
      strict = dice.chance(10)
      columns = Array.new(dice.between(1, 6)) { Column.new(dice.name(name)) }
      autoincrement = dice.chance(25)
      parts = columns.each_with_index.map do |column, index|
        definition = autoincrement && index.zero? ? 'INTEGER PRIMARY KEY AUTOINCREMENT' : column_definition(column, columns, strict)
        "#{noise}#{quote(column.name)} #{definition}#{noise}"
      end
      keys = []
      unless autoincrement
        keys << dice.some(columns.reject(&:generated), 1, 2)
        parts << "#{constraint_name(name)}PRIMARY KEY (#{keys.first.map { |column| quote(column.name) }.join(', ')})#{dice.pick(CONFLICTS)}"
      end
      parts.concat(table_constraints(name, columns))
      options = [('WITHOUT ROWID' if !autoincrement && dice.chance(15)), ('STRICT' if strict)].compact.join(', ')
      head = "CREATE TABLE#{' IF NOT EXISTS' if dice.chance(20)}#{noise} #{quote(name)}#{noise} ("
      @relations << Relation.new(name, :table, columns, keys) if add(head, parts, "#{noise})#{options}#{noise}")
    end

    def column_definition(column, columns, strict)
      type = dice.pick(strict ? STRICT_TYPES : TYPES)
      source = dice.pick(columns.reject { |other| other.equal?(column) || other.generated })
      if source && dice.chance(10)
        column.generated = true
        return "#{type} #{'GENERATED ALWAYS ' if dice.chance(70)}AS (#{expression(source)})#{dice.pick(['', ' VIRTUAL', ' STORED'])}"
      end
      options = []
      options << "DEFAULT #{dice.pick(DEFAULTS)}" if dice.chance(40)
      options << "NOT NULL#{dice.pick(CONFLICTS)}" if dice.chance(30)
      options << "COLLATE #{dice.pick(%w[NOCASE RTRIM BINARY])}" if dice.chance(15)
      options << "UNIQUE#{dice.pick(CONFLICTS)}" if dice.chance(10)
      options << "CHECK (#{predicate(column)})" if dice.chance(12)
      options << "REFERENCES #{quote(dice.pick(relations(:table)).name)}#{dice.pick(REFERENCE_ACTIONS)}" if relations(:table).any? && dice.chance(12)
      [type, *dice.some(options, options.size, options.size)].join(' ')
    end

    def table_constraints(name, columns)
      constraints = []
      constraints << "#{constraint_name(name)}UNIQUE (#{quote(dice.pick(columns).name)})#{dice.pick(CONFLICTS)}" if dice.chance(20)
      constraints << "#{constraint_name(name)}CHECK (#{noise}#{predicate(dice.pick(columns))}#{noise})" if dice.chance(30)
      target = dice.pick(relations(:table))
      if target && dice.chance(30)
        constraints << "#{constraint_name(name)}FOREIGN KEY (#{quote(dice.pick(columns).name)}) REFERENCES #{quote(target.name)} " \
                       "(#{quote(dice.pick(target.columns).name)})#{dice.pick(REFERENCE_ACTIONS)}"
      end
      constraints
    end

    def constraint_name(scope) = dice.chance(50) ? "CONSTRAINT #{quote(dice.name([scope, :constraint]))} " : ''

    def expression(column)
      dice.pick(['lower(%s)', "%s || ' '' ;'", 'length(%s) + 1', "coalesce(%s, 'a, b)')", "CASE WHEN %s = 'END' THEN 1 ELSE 2 END", '%s']).gsub('%s') { plain_quote(column.name) }
    end

    def predicate(column)
      dice.pick(['%s > 0', "%s <> 'it''s ('", "%s IN ('a', 'b;')", 'length(%s) < 5', '%s IS NOT NULL', "%s LIKE '--%'", "%s GLOB '[a-z]*'"]).gsub('%s') { plain_quote(column.name) }
    end

    def table_as
      source = dice.pick(relations(:table))
      name = dice.name(:relation)
      column = dice.pick(source.columns)
      created = add("CREATE TABLE #{quote(name)} AS SELECT #{plain_quote(column.name)} FROM #{plain_quote(source.name)}")
      @relations << Relation.new(name, :table, [Column.new(column.name)], []) if created
    end

    # Its shadow tables are in sqlite_master too, but CREATE VIRTUAL TABLE creates them
    def virtual_table
      name = dice.name(:relation)
      add("CREATE VIRTUAL TABLE #{quote(name)} USING fts5(title, \"body text\"#{dice.pick(['', ", tokenize = 'porter ascii'", ", content=''"])})")
    end

    def index
      relation = dice.pick(relations(:table))
      column = dice.pick(relation.columns)
      other = dice.pick(relation.columns)
      keys = [dice.pick(["#{quote(column.name)}#{dice.pick(['', ' DESC', ' COLLATE NOCASE', ' COLLATE NOCASE ASC'])}", expression(column)])]
      keys << quote(other.name) if dice.chance(30)
      condition = " WHERE #{noise}#{predicate(other)}" if dice.chance(25)
      add("CREATE #{'UNIQUE ' if dice.chance(15)}INDEX#{' IF NOT EXISTS' if dice.chance(10)} #{quote(dice.name(:relation))}#{noise} ON #{quote(relation.name)} (",
          keys, ")#{condition}#{noise}")
    end

    def view
      source = dice.pick(relations(:table, :view))
      column = dice.pick(source.columns)
      name = dice.name(:relation)
      columns = [Column.new(dice.name(name))]
      from = plain_quote(source.name)
      query = dice.pick([
        "SELECT #{plain_quote(column.name)} AS #{plain_quote(columns.first.name)} FROM #{from}", "SELECT #{literal(dice.text)} AS #{plain_quote(columns.first.name)}",
        "WITH q(n) AS (SELECT count(*) FROM #{from}) SELECT n AS #{plain_quote(columns.first.name)} FROM q",
        "SELECT #{expression(column)} AS #{plain_quote(columns.first.name)}#{noise} FROM #{from} WHERE #{predicate(column)}"
      ])
      header = dice.chance(15) ? " (#{quote(columns.first.name)})" : ''
      created = add("CREATE VIEW#{' IF NOT EXISTS' if dice.chance(10)} #{quote(name)}#{header}#{noise} AS#{noise} #{query}#{noise}")
      @relations << Relation.new(name, :view, columns, []) if created
    end

    def trigger
      relation = dice.pick(relations(:table, :table, :view))
      target = dice.pick(relations(:table))
      column = dice.pick(relation.columns)
      event = dice.pick(['INSERT', 'DELETE', 'UPDATE', "UPDATE OF #{quote(column.name)}"])
      timing = relation.kind == :view ? 'INSTEAD OF' : dice.pick(%w[BEFORE AFTER])
      condition = " WHEN #{event == 'INSERT' ? 'NEW' : 'OLD'}.#{plain_quote(column.name)} IS NOT NULL" if dice.chance(25)
      add("CREATE TRIGGER #{quote(dice.name(:relation))}#{noise} #{timing} #{event} ON #{quote(relation.name)}#{' FOR EACH ROW' if dice.chance(40)}#{condition}#{noise} BEGIN\n" \
          "#{trigger_body(target)}END#{noise}")
    end

    def trigger_body(target)
      statements = [
        "DELETE FROM #{plain_quote(target.name)}", "SELECT CASE WHEN 1 THEN RAISE(ABORT, 'no; END') END", "SELECT 'BEGIN'", "SELECT #{literal(dice.text)}",
        "UPDATE #{plain_quote(target.name)} SET #{plain_quote(target.columns.first.name)} = 1 WHERE 0"
      ]
      dice.some(statements, 1, 3).map { |statement| "  #{statement}#{noise};#{noise}\n" }.join
    end

    def add_column
      relation = dice.pick(relations(:table))
      column = Column.new(dice.name(relation.name))
      definition = dice.pick(['TEXT', "TEXT DEFAULT 'it''s'", 'INTEGER NOT NULL DEFAULT 0', "varchar(20) CHECK (#{predicate(column)})", '/* why */ TEXT -- it is'])
      relation.columns += [column] if add("ALTER TABLE #{quote(relation.name)} ADD COLUMN #{quote(column.name)} #{definition}")
    end

    def drop_column
      relation = dice.pick(relations(:table))
      column = relation.columns.last
      return if relation.columns.size < 3 || column.generated

      relation.columns -= [column] if add("ALTER TABLE #{quote(relation.name)} DROP COLUMN #{quote(column.name)}")
    end

    def rename
      relation = dice.pick(relations(:table))
      if dice.chance(50)
        name = dice.name(:relation)
        relation.name = name if add("ALTER TABLE #{quote(relation.name)} RENAME TO #{quote(name)}")
      else
        column = dice.pick(relation.columns)
        name = dice.name(relation.name)
        column.name = name if add("ALTER TABLE #{quote(relation.name)} RENAME COLUMN #{quote(column.name)} TO #{quote(name)}")
      end
    end

    def pragma = add("PRAGMA #{dice.pick(%w[user_version application_id])} = #{dice.pick([1, 42, 2_000_000_000, -5])}")

    # Leaves sqlite_stat1 behind, which is not part of the schema
    def analyze = add('ANALYZE')
  end
end
