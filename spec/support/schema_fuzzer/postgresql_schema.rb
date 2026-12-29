# frozen_string_literal: true

require_relative 'dice'
require_relative 'model'
require_relative 'postgresql_tables'
require_relative 'postgresql_partitions'
require_relative 'postgresql_changes'
require_relative 'postgresql_code'
require_relative 'postgresql_serials'
require_relative 'postgresql_bystanders'

module SchemaFuzzer
  # Random PostgreSQL schema: a sequence of DDL statements built from one seed
  #
  # Statements run while they are generated, so a statement only refers to objects
  # the server accepted before it.
  class PostgresqlSchema
    include PostgresqlTables
    include PostgresqlPartitions
    include PostgresqlChanges
    include PostgresqlCode
    include PostgresqlSerials
    include PostgresqlBystanders

    # Action => weight; an action without what it needs (a table, a view, ...) does nothing
    ACTIONS = {
      enum: 3, composite: 2, domain: 3, range_type: 1, collation: 1, sequence: 2, text_search: 1, extension: 1,
      table: 9, typed_table: 1, temporal_table: 1, partitioned_table: 3, partition: 5, partition_existing_table: 2, detach: 1, inherited_table: 2, unique_index_key: 2,
      index: 10, foreign_key: 5, statistics: 2, table_setting: 3, constraint: 4,
      add_column: 3, drop_column: 2, rename: 4, alter_column: 3, alter_type: 2, enum_label: 1, drop_table: 1,
      function: 6, relation_function: 3, trigger_function: 2, aggregate: 1, trigger: 4, migrations: 1,
      view: 6, materialized_view: 3, rule: 1, policy: 2, comment: 6, serial_table: 4, serial_change: 9, bystander: 6
    }.freeze
    ACTION_POOL = ACTIONS.flat_map { |action, weight| [action] * weight }.freeze

    attr_reader :statements, :rejections

    # @yieldparam sql [String] Statement to execute
    # @yieldreturn [String, nil] The server's error when it rejects the statement
    def initialize(seed, server_version:, size: nil, &execute)
      @dice = Dice.new(seed)
      @server_version = server_version
      @size = size
      @execute = execute
      @judged = false
      @statements = []
      @rejections = []
      @relations = []
      @types = []
      @routines = []
      @trigger_functions = []
      @sequences = []
      @indexes = []
      @comment_targets = []
      @collations = []
      @extensions = []
      # Tables a function returns rows of. They get no more columns: a view over the function would be printed
      # with the columns of its time, and with all of them after a reload (the same meaning, another spelling)
      @row_types = []
      # Partition or inheritance child => its parents
      @parents = {}.compare_by_identity
      # Tables a foreign key refers to
      @referenced = []
      # Tables with a constraint that is NOT VALID
      @unvalidated = []
      # Functions that take a row, with the table it is of
      @row_readers = []
      @aggregates = []
      @foreign_server = nil
    end

    # @return [Array<Statement>] The accepted statements
    def generate
      plain_table
      table
      (@size || dice.between(8, 45)).times { send(dice.pick(ACTION_POOL)) }
      statements
    end

    # Adds what may only be judged by its meaning to the generated schema, see Statement
    #
    # @return [Array<Statement>] All accepted statements
    def generate_judged
      @judged = true
      dice.between(2, 4).times { nested_array }
      statements
    end

    private

    attr_reader :dice

    # @return [Boolean] Whether the server accepted the statement
    def add(head, parts = [], tail = '')
      statement = Statement.new(head:, parts:, tail:, judged: @judged)
      error = @execute.call(statement.to_s)
      error ? rejections << [statement.to_s, error] : statements << statement
      error.nil?
    end

    def since?(major) = @server_version >= major * 10_000

    def quote(name) = %("#{name.gsub('"', '""')}")

    # For types and functions: a built-in one of the same name would win
    def qualified(name) = "public.#{quote(name)}"

    def quote_all(names) = names.map { |name| quote(name) }.join(', ')

    # A string literal in one of the notations PostgreSQL accepts
    def literal(value)
      case dice.between(1, 10)
      when 1..2 then "E'#{value.gsub('\\') { '\\\\' }.gsub("'", "\\\\'").gsub("\n", '\\n')}'"
      when 3 then dollar_quote(value)
      else plain_literal(value)
      end
    end

    def plain_literal(value) = "'#{value.gsub("'", "''")}'"

    def dollar_quote(value)
      tag = ['$$', '$_$', '$body$', '$function$', '$é1$'].reject { |candidate| "#{value}$".include?(candidate) }
      # A value ending in "$" would extend the closing tag
      tag = tag.reject { |candidate| candidate == '$$' && value.end_with?('$') }
      dice.pick(tag).then { |chosen| "#{chosen}#{value}#{chosen}" }
    end

    # Fills a %s template of PostgresqlTypes
    def fill(template, expression) = template.gsub(/%[s%]/) { |match| match == '%s' ? expression : '%' }

    def relations(*kinds) = @relations.select { |relation| kinds.include?(relation.kind) }

    def tables = relations(:table, :partitioned, :partition)

    def commentable(kind, reference)
      @comment_targets << "#{kind} #{reference}"
    end

    # Always accepted, so that every action finds a table with a key
    def plain_table
      name = dice.name(:relation)
      columns = [Column.new(dice.name(name), 'bigint', :number), Column.new(dice.name(name), 'text', :text)]
      add("CREATE TABLE #{quote(name)} (", ["#{quote(columns.first.name)} bigint PRIMARY KEY", "#{quote(columns.last.name)} text"], ')')
      register(name, :table, columns, [columns.first(1)])
    end

    # The one table whose rows are dumped
    def migrations
      return if @migrations

      @migrations = true
      add('CREATE TABLE schema_migrations (version character varying NOT NULL PRIMARY KEY)')
      versions = Array.new(dice.between(0, 60)) { |index| "('#{20_200_101_000_000 + (index * dice.between(1, 9))}')" }.uniq
      add('INSERT INTO schema_migrations (version) VALUES ', versions) if versions.any?
    end

    # --- types -----------------------------------------------------------------

    def enum
      name = dice.name(:relation)
      labels = Array.new(dice.between(0, 5)) { dice.text.byteslice(0, 60).scrub('') }.uniq
      return unless add("CREATE TYPE #{quote(name)} AS ENUM (", labels.map { |label| plain_literal(label) }, ')')

      @types << CustomType.new(name, :enum, labels.map { |label| plain_literal(label) })
      commentable('TYPE', qualified(name))
    end

    def enum_label
      type = dice.pick(@types.select { |candidate| candidate.family == :enum && candidate.literals.any? })
      return unless type

      label = plain_literal("label #{dice.between(1, 999)}")
      return unless add("ALTER TYPE #{qualified(type.name)} ADD VALUE #{label} #{dice.pick(%w[BEFORE AFTER])} #{dice.pick(type.literals)}")

      type.literals += [label]
    end

    def composite
      name = dice.name(:relation)
      # The first attribute is always "a": predicates and expressions refer to it
      attributes = ["a text#{" COLLATE #{dice.pick(COLLATIONS)}" if dice.chance(20)}"] +
                   Array.new(dice.between(0, 3)) { "#{quote(dice.name(name))} #{column_type.first}" }
      return unless add("CREATE TYPE #{quote(name)} AS (", attributes, ')')

      @types << CustomType.new(name, :composite, attributes.size == 1 ? ["ROW('it''s, x')", "'(\"a,b\")'"] : [])
      commentable('TYPE', qualified(name))
      commentable('COLUMN', "#{quote(name)}.a")
    end

    def domain
      name = dice.name(:relation)
      base, family = column_type
      options = []
      options << "COLLATE #{dice.pick(COLLATIONS)}" if family == :text && dice.chance(20)
      options << "DEFAULT #{default_for(family)}" if dice.chance(30)
      options << 'NOT NULL' if dice.chance(15)
      dice.between(0, 2).times do
        check = predicate(family, 'VALUE')
        options << "#{"CONSTRAINT #{quote(dice.name(name))} " if dice.chance(60)}CHECK (#{check})" if check
      end
      return unless add("CREATE DOMAIN #{quote(name)} AS #{base} #{options.join(' ')}")

      check = predicate(family, 'VALUE') if dice.chance(15)
      add("ALTER DOMAIN #{qualified(name)} ADD CONSTRAINT #{quote(dice.name(name))} CHECK (#{check}) NOT VALID") if check
      @types << CustomType.new(name, family, [])
      commentable('DOMAIN', qualified(name))
    end

    def range_type
      name = dice.name(:relation)
      subtype = dice.pick(['float8', 'text', 'text, collation = "C"', 'time', 'uuid', 'inet', 'float8, subtype_diff = float8mi', 'varchar, subtype_opclass = text_pattern_ops'])
      multirange = ", multirange_type_name = #{quote(dice.name(:relation))}" if dice.chance(30)
      return unless add("CREATE TYPE #{quote(name)} AS RANGE (subtype = #{subtype}#{multirange})")

      @types << CustomType.new(name, :custom_range, ["'empty'", "'(,)'"])
      commentable('TYPE', qualified(name))
    end

    def collation
      name = dice.name(:relation)
      options = dice.pick([
        "provider = icu, locale = 'und-u-ks-level2', deterministic = false", "provider = icu, locale = 'de-u-co-phonebk'", "locale = 'C'",
        "lc_collate = 'C', lc_ctype = 'POSIX'"
      ])
      return unless add("CREATE COLLATION #{quote(name)} (#{options})")

      @collations << quote(name)
      commentable('COLLATION', quote(name))
    end

    def text_search
      name = dice.name(:relation)
      kind = dice.pick(%i[configuration dictionary])
      if kind == :configuration
        return unless add("CREATE TEXT SEARCH CONFIGURATION #{quote(name)} (COPY = pg_catalog.#{dice.pick(%w[simple english])})")

        add("ALTER TEXT SEARCH CONFIGURATION #{quote(name)} DROP MAPPING FOR #{dice.pick(%w[url email host])}") if dice.chance(50)
      else
        return unless add("CREATE TEXT SEARCH DICTIONARY #{quote(name)} (TEMPLATE = pg_catalog.simple, STOPWORDS = english, ACCEPT = false)")
      end
      commentable("TEXT SEARCH #{kind.upcase}", quote(name))
    end

    def extension
      name, type, family = dice.pick([['citext', 'citext', :text], ['hstore', 'hstore', :hstore], ['uuid-ossp', nil, nil]])
      return if @extensions.include?(name)
      return unless add("CREATE EXTENSION #{quote(name)}")

      @extensions << name
      @types << CustomType.new(type, family, []) if type
      @routines << Routine.new('uuid_generate_v4', :uuid, 'uuid_generate_v4()') if name == 'uuid-ossp'
    end

    def sequence
      name = dice.name(:relation)
      options = dice.some(['AS integer', 'INCREMENT BY 5', 'MINVALUE 1', 'MAXVALUE 100000', 'START WITH 7', 'CACHE 10', 'CYCLE'], 0, 4)
      options = ['AS smallint', 'INCREMENT BY -1', 'MAXVALUE -1', 'START WITH -5'] if dice.chance(15)
      return unless add("CREATE #{'UNLOGGED ' if since?(15) && dice.chance(5)}SEQUENCE #{quote(name)} #{options.join(' ')}")

      @sequences << name
      commentable('SEQUENCE', quote(name))
      owner = dice.pick(relations(:table))
      add("ALTER SEQUENCE #{quote(name)} OWNED BY #{quote(owner.name)}.#{quote(owner.columns.first.name)}") if owner&.columns&.any? && dice.chance(25)
    end

    # --- columns ---------------------------------------------------------------

    # @return [Array(String, Symbol)] Type as written in DDL and its family
    def column_type
      if @types.any? && dice.chance(20)
        type = dice.pick(@types)
        base = qualified(type.name)
        family = type.family == :enum ? type : type.family
        family = type if type.literals.any?
      elsif dice.chance(2) && tables.any?
        base = qualified(dice.pick(tables).name)
        family = :row
      else
        family = dice.chance(60) ? dice.pick(COMMON) : dice.pick(TYPES.keys)
        base = dice.pick(TYPES.fetch(family))
      end
      return [base, family] unless dice.chance(12)

      ["#{base}#{dice.pick(['[]', '[]', '[][]', '[3]', ' ARRAY'])}", :array]
    end

    def family_name(family) = family.is_a?(CustomType) ? family.family : family

    def default_for(family)
      return dice.pick(family.literals + ['NULL']) if family.is_a?(CustomType)
      return literal(dice.text) if family == :text && dice.chance(60)
      return text_default if family == :text
      return dice.pick(["'{}'", 'NULL', "'{NULL}'"]) if family == :array
      return "nextval(#{plain_literal(quote(dice.pick(@sequences)))})" if family == :number && @sequences.any? && dice.chance(20)

      calls = @routines.select { |routine| routine.call && (routine.kind == family || (routine.kind == :count && family == :number)) }
      return dice.pick(calls).call if calls.any? && dice.chance(40)

      dice.pick(DEFAULTS.fetch(family, []) + ['NULL'])
    end

    def text_default
      dice.pick([
        'CURRENT_USER', "('a' || E'\\n' || 'b')", "'x'::text", "upper('a;b')", 'md5((random())::text)', "'5'::character varying", 'NULL::character varying',
        "concat_ws(', ', 'a', 'b')", "to_char(now(), 'YYYY \"it''s\" MM')", "('it''s' COLLATE \"C\")", "current_setting('app.\"x', true)"
      ])
    end

    def predicate(family, expression)
      templates = PREDICATES[family_name(family)]
      return if templates.nil?

      fill(dice.pick(templates), expression)
    end

    # A condition over an array in an array, wherever a schema can have one
    def nested_array
      relation, column = dice.pick(relations(:table, :partitioned).flat_map { |table| table.columns.map { |candidate| [table, candidate] } }
                                                                  .select { |_, candidate| NESTED_ARRAYS.key?(family_name(candidate.family)) })
      return unless column

      name = quote(dice.name(:relation))
      table = quote(relation.name)
      condition = fill(dice.pick(NESTED_ARRAYS[family_name(column.family)]), quote(column.name))
      add(dice.pick([
        "CREATE VIEW #{name} AS SELECT #{condition} AS nested FROM #{table}", "CREATE POLICY #{name} ON #{table} USING (#{condition})",
        "ALTER TABLE #{table} ADD CONSTRAINT #{name} CHECK (#{condition}) NOT VALID", "CREATE INDEX #{name} ON #{table} ((#{condition}))"
      ]))
    end

    # A predicate over some column of the relation
    def relation_predicate(relation)
      candidates = relation.columns.select { |column| PREDICATES.key?(family_name(column.family)) }
      return if candidates.empty?

      routine = dice.pick(@routines.select { |candidate| candidate.kind == :immutable }) if dice.chance(10)
      first, second = dice.some(candidates, 1, 2).map { |column| predicate(column.family, quote(column.name)) }
      first = "(#{first} OR #{qualified(routine.name)}(3) > 2)" if routine
      second ? "#{first} #{dice.pick(%w[AND OR])} #{second}" : first
    end

    # A scalar expression over some column of the relation
    def relation_expression(relation, prefix: '')
      column = dice.pick(relation.columns.select { |candidate| EXPRESSIONS.key?(family_name(candidate.family)) && candidate.generated != :virtual })
      fill(dice.pick(EXPRESSIONS.fetch(family_name(column.family))), "#{prefix}#{quote(column.name)}") if column
    end
  end
end
