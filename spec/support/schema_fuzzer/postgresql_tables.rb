# frozen_string_literal: true

require_relative 'model'
require_relative 'postgresql_types'

module SchemaFuzzer
  # Tables, keys, constraints, indexes and statistics
  module PostgresqlTables
    include PostgresqlTypes

    STORAGE_PARAMETERS = [
      'fillfactor = 70', 'autovacuum_enabled = false', 'autovacuum_vacuum_scale_factor = 0.05', 'parallel_workers = 3', 'toast_tuple_target = 256'
    ].freeze
    FOREIGN_KEY_ACTIONS = ['NO ACTION', 'RESTRICT', 'CASCADE', 'SET NULL', 'SET DEFAULT'].freeze
    # Types whose btree operator class can back a key
    KEY_FAMILIES = %i[number text date timestamp uuid boolean].freeze
    GIST_FAMILIES = %i[range daterange box].freeze

    private

    def table
      name = dice.name(:relation)
      columns, parts = new_columns(name, dice.between(1, 7))
      keys = inline_keys(name, columns, parts)
      parts.concat(check_parts(name, columns))
      parts << exclusion_part(name, columns) if dice.chance(5)
      options = " WITH (#{dice.some(STORAGE_PARAMETERS, 1, 3).join(', ')})" if dice.chance(12)
      return unless add("CREATE #{'UNLOGGED ' if dice.chance(5)}TABLE #{quote(name)} (\n  ", parts.compact, "\n)#{options}")

      register(name, :table, columns, keys)
    end

    # Its columns come from a composite type and change with it
    def typed_table
      type = dice.pick(@types.select { |candidate| candidate.family == :composite })
      return unless type

      name = dice.name(:relation)
      parts = dice.chance(50) ? ['a WITH OPTIONS NOT NULL', "CHECK (a <> 'x')"] : []
      created = add("CREATE TABLE #{quote(name)} OF #{qualified(type.name)}#{' (' if parts.any?}", parts, (')' if parts.any?).to_s)
      register(name, :typed, [Column.new('a', 'text', :text)]) if created
    end

    # PostgreSQL 18: a key without overlapping periods, and a foreign key on it
    def temporal_table
      return unless since?(18)

      name = dice.name(:relation)
      columns = [Column.new(dice.name(name), 'int4range', :range), Column.new(dice.name(name), 'daterange', :daterange)]
      names = columns.map { |column| quote(column.name) }
      parts = [*names.zip(columns).map { |quoted, column| "#{quoted} #{column.type}" }, "#{constraint_name(name)}PRIMARY KEY (#{names.join(', ')} WITHOUT OVERLAPS)"]
      return unless add("CREATE TABLE #{quote(name)} (", parts, ')')

      register(name, :table, columns)
      add("CREATE TABLE #{quote(dice.name(:relation))} (a int4range, b daterange, ",
          ["#{constraint_name(name)}FOREIGN KEY (a, PERIOD b) REFERENCES #{quote(name)} (#{names.first}, PERIOD #{names.last})"], ')')
    end

    def register(name, kind, columns, keys = [])
      Relation.new(name, kind, columns, keys).tap do |relation|
        @relations << relation
        commentable({ view: 'VIEW', matview: 'MATERIALIZED VIEW' }.fetch(kind, 'TABLE'), quote(name))
        columns.each { |column| commentable('COLUMN', "#{quote(name)}.#{quote(column.name)}") if dice.chance(20) }
      end
    end

    def new_columns(scope, count)
      columns = Array.new(count) { Column.new(dice.name(scope), *column_type) }
      parts = columns.each_with_index.map do |column, index|
        # The options first: a serial, identity or generated column changes its type
        options = column_options(scope, column, columns.first(index))
        "#{quote(column.name)} #{column.type}#{options}"
      end
      [columns, parts]
    end

    def column_options(scope, column, previous)
      value = value_option(column, previous)
      options = []
      options << "COLLATE #{dice.pick(COLLATIONS + @collations)}" if column.family == :text && dice.chance(12)
      options << value
      options << not_null_option(scope) if dice.chance(30)
      options << "CHECK (#{predicate(column.family, quote(column.name))})" if PREDICATES.key?(family_name(column.family)) && dice.chance(6)
      options.compact.map { |option| " #{option}" }.join
    end

    # DEFAULT, identity, serial or generation expression
    def value_option(column, previous)
      case dice.between(1, 100)
      when 1..35 then "DEFAULT #{default_for(column.family)}"
      when 36..42 then generated_option(column, previous)
      when 43..50 then number_option(column)
      end
    end

    def generated_option(column, previous)
      # The text of a date depends on DateStyle, so it is not immutable
      source = dice.pick(previous.reject { |other| other.generated || other.family == :date || !EXPRESSIONS.key?(family_name(other.family)) })
      return unless source

      column.type = 'text'
      column.family = :text
      column.generated = since?(18) && dice.chance(50) ? :virtual : :stored
      expression = fill(dice.pick(EXPRESSIONS.fetch(family_name(source.family))), quote(source.name))
      "GENERATED ALWAYS AS ((#{expression})::text) #{column.generated.upcase}"
    end

    def number_option(column)
      return unless column.family == :number

      column.type = dice.pick(%w[integer bigint smallint serial bigserial smallserial])
      return if column.type.end_with?('serial')

      sequence = " (#{dice.some(['START WITH 10', 'INCREMENT BY 3', 'CACHE 5', 'CYCLE', 'MAXVALUE 30000'], 1, 3).join(' ')})" if dice.chance(50)
      "GENERATED #{dice.pick(['ALWAYS', 'BY DEFAULT'])} AS IDENTITY#{sequence}"
    end

    def not_null_option(scope)
      return 'NOT NULL' unless since?(18) && dice.chance(20)

      "CONSTRAINT #{quote(dice.name([scope, :constraint]))} NOT NULL"
    end

    # PRIMARY KEY and UNIQUE clauses; returns the keys (lists of columns) a foreign key can reference
    def inline_keys(name, columns, parts)
      candidates = columns.select { |column| key_column?(column) }
      return [] if candidates.empty?

      keys = []
      if dice.chance(60)
        key = dice.some(candidates.reject(&:generated), 1, 3)
        suffix = index_suffix
        parts << "#{constraint_name(name)}PRIMARY KEY (#{quote_all(key.map(&:name))})#{suffix}" if key.any?
        keys << key if key.any? && suffix.exclude?('DEFERRABLE')
      end
      if dice.chance(25)
        key = dice.some(candidates, 1, 2)
        suffix = index_suffix
        parts << "#{constraint_name(name)}UNIQUE#{' NULLS NOT DISTINCT' if since?(15) && dice.chance(20)} (#{quote_all(key.map(&:name))})#{suffix}"
        keys << key unless suffix.include?('DEFERRABLE')
      end
      keys
    end

    def key_column?(column) = KEY_FAMILIES.include?(column.family) && column.generated != :virtual

    def constraint_name(scope)
      return if dice.chance(50)

      name = quote(dice.name([scope, :constraint]))
      commentable('CONSTRAINT', "#{name} ON #{quote(scope)}") if dice.chance(20)
      "CONSTRAINT #{name} "
    end

    def index_suffix
      dice.pick(['', '', '', '', ' WITH (fillfactor = 80)', ' DEFERRABLE', ' DEFERRABLE INITIALLY DEFERRED'])
    end

    def check_parts(name, columns, partitioned: false)
      relation = Relation.new(name, :table, columns, [])
      Array.new(dice.between(0, 2)) do
        check = relation_predicate(relation)
        "#{constraint_name(name)}CHECK (#{check})#{' NO INHERIT' if !partitioned && dice.chance(8)}#{' NOT ENFORCED' if since?(18) && dice.chance(8)}" if check
      end
    end

    def exclusion_part(name, columns)
      column = columns.find { |candidate| GIST_FAMILIES.include?(candidate.family) } || columns.find { |candidate| key_column?(candidate) }
      return unless column

      method, operator = KEY_FAMILIES.include?(column.family) ? %w[btree =] : %w[gist &&]
      where = " WHERE (#{quote(column.name)} IS NOT NULL)" if dice.chance(40)
      "#{constraint_name(name)}EXCLUDE USING #{method} (#{quote(column.name)} WITH #{operator})#{where}"
    end

    # --- indexes, keys and statistics ---------------------------------------------

    def index
      relation = dice.pick(relations(:table, :table, :partitioned, :partition, :matview))
      return unless relation

      name = dice.name(:relation) if dice.chance(75)
      method, keys = index_keys(relation)
      return if keys.empty?

      unique = method == 'btree' && relation.kind != :partitioned && dice.chance(15)
      created = add("CREATE #{'UNIQUE ' if unique}INDEX #{"#{quote(name)} " if name}ON #{'ONLY ' if relation.kind == :partitioned && dice.chance(15)}" \
                    "#{quote(relation.name)} USING #{method} (", keys, ")#{index_options(relation, method, unique)}")
      return unless created && name

      @indexes << [name, relation, unique]
      commentable('INDEX', quote(name))
    end

    def index_keys(relation)
      column = dice.pick(relation.columns.reject { |candidate| candidate.generated == :virtual })
      return ['btree', []] unless column

      quoted = quote(column.name)
      case family_name(column.family)
      when :jsonb then ['gin', [dice.pick([quoted, "#{quoted} jsonb_path_ops", "(#{quoted} -> 'a')"])]]
      when :tsvector then dice.pick([['gin', [quoted]], ['gist', ["#{quoted} tsvector_ops (siglen = 100)"]]])
      when :array, :text_array, :number_array then ['gin', [quoted]]
      when :range, :daterange, :tstzrange, :point, :box, :custom_range, :multirange then ['gist', [quoted]]
      when :inet then ['gist', ["#{quoted} inet_ops"]]
      else dice.chance(12) ? [dice.pick(%w[hash brin]), [quoted]] : ['btree', btree_keys(relation)]
      end
    end

    def btree_keys(relation)
      candidates = relation.columns.select { |column| key_column?(column) || column.family.is_a?(CustomType) }
      keys = dice.some(candidates, 1, 3).map do |column|
        suffix = dice.pick(['', '', '', ' DESC', ' DESC NULLS LAST', ' ASC NULLS FIRST'])
        class_name = dice.pick(['', '', '', ' COLLATE "C"', ' text_pattern_ops', " COLLATE #{dice.pick(COLLATIONS + @collations)}"]) if column.type == 'text'
        "#{quote(column.name)}#{class_name}#{suffix}"
      end
      if dice.chance(35)
        expression = relation_expression(relation)
        keys << "(#{expression})" if expression
      end
      routine = dice.pick(@routines.select { |candidate| candidate.kind == :immutable })
      number = dice.pick(relation.columns.select { |column| column.family == :number && column.generated != :virtual })
      keys << "#{qualified(routine.name)}(#{quote(number.name)}::integer)" if routine && number && dice.chance(25)
      keys
    end

    def index_options(relation, method, unique)
      options = +''
      included = dice.pick(relation.columns.reject { |column| column.generated == :virtual })
      options << " INCLUDE (#{quote(included.name)})" if method == 'btree' && included && dice.chance(12)
      options << ' NULLS NOT DISTINCT' if unique && since?(15) && dice.chance(20)
      if dice.chance(12)
        options << " WITH (#{{ 'btree' => 'fillfactor = 70, deduplicate_items = off', 'gin' => 'fastupdate = off', 'brin' => 'pages_per_range = 32' }
                           .fetch(method, 'fillfactor = 70')})"
      end
      condition = relation_predicate(relation) if dice.chance(20)
      options << " WHERE #{condition}" if condition
      options
    end

    # A unique index, which foreign keys can reference like a constraint
    def unique_index_key
      relation = dice.pick(relations(:table))
      column = relation && dice.pick(relation.columns.select { |candidate| key_column?(candidate) && !candidate.generated })
      return unless column

      name = dice.name(:relation)
      return unless add("CREATE UNIQUE INDEX #{quote(name)} ON #{quote(relation.name)} (#{quote(column.name)})")

      relation.keys += [[column]]
      @indexes << [name, relation, true]
    end

    def foreign_key
      referenced = dice.pick(tables.select { |relation| relation.keys.any? })
      relation = dice.chance(15) ? referenced : dice.pick(tables.reject { |candidate| candidate.kind == :partition } - @row_types)
      return if referenced.nil? || relation.nil? || @row_types.include?(relation)

      key = dice.pick(referenced.keys)
      columns = key.map { |column| Column.new(dice.name(relation.name), column.type.sub('serial', 'int'), column.family) }
      added = columns.map { |column| "ADD COLUMN #{quote(column.name)} #{column.type}" }
      added << "ADD #{constraint_name(relation.name)}FOREIGN KEY (#{quote_all(columns.map(&:name))}) REFERENCES " \
               "#{quote(referenced.name)} (#{quote_all(key.map(&:name))})#{foreign_key_options(relation, referenced, columns)}"
      return unless add("ALTER TABLE #{quote(relation.name)} ", added)

      relation.columns += columns
      @referenced << referenced
    end

    def foreign_key_options(relation, referenced, columns)
      options = +''
      options << ' MATCH FULL' if dice.chance(15)
      options << " ON DELETE #{dice.pick(FOREIGN_KEY_ACTIONS)}" if dice.chance(50)
      # Not on a partitioned table: PostgreSQL copies the column number to partitions that number their columns differently
      options << " (#{quote(columns.first.name)})" if since?(15) && relation.kind == :table && options.end_with?('SET NULL', 'SET DEFAULT') && dice.chance(40)
      options << " ON UPDATE #{dice.pick(FOREIGN_KEY_ACTIONS)}" if dice.chance(30)
      options << dice.pick(['', '', ' DEFERRABLE', ' DEFERRABLE INITIALLY DEFERRED'])
      if relation.kind != :partitioned || since?(18)
        # The server keeps a copy per referenced partition, and copies made for later partitions are valid
        options << ' NOT VALID' if referenced.kind != :partitioned && dice.chance(10)
        options << ' NOT ENFORCED' if since?(18) && dice.chance(8)
      end
      options
    end

    def constraint
      relation = dice.pick(tables)
      reader = dice.pick(@row_readers.select { |_, argument| argument.equal?(relation) })
      # A check that needs a function that needs the table
      check = reader ? "#{qualified(reader.first)}(#{quote(relation.name)}) <> 'y'" : relation_predicate(relation)
      return unless check

      validity = dice.chance(25) ? ' NOT VALID' : ''
      added = add("ALTER TABLE #{quote(relation.name)} ADD #{constraint_name(relation.name)}CHECK (#{check})#{validity}")
      @unvalidated << relation if added && validity.present?
    end

    def statistics
      relation = dice.pick(relations(:table, :partitioned, :matview))
      return unless relation

      name = dice.name(:relation)
      columns = dice.some(relation.columns.select { |column| key_column?(column) && !column.generated }, 0, 3).map { |column| quote(column.name) }
      expression = relation_expression(relation) if dice.chance(40)
      columns << "(#{expression})" if expression
      return if columns.empty? || (columns.one? && expression.nil?)

      kinds = " (#{dice.some(%w[ndistinct dependencies mcv], 1, 3).join(', ')})" if columns.size > 1 && dice.chance(60)
      return unless add("CREATE STATISTICS #{quote(name)}#{kinds} ON ", columns, " FROM #{quote(relation.name)}")

      add("ALTER STATISTICS #{quote(name)} SET STATISTICS 50") if dice.chance(25)
      commentable('STATISTICS', quote(name))
    end
  end
end
