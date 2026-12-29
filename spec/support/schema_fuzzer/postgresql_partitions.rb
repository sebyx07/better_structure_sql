# frozen_string_literal: true

require_relative 'model'
require_relative 'postgresql_types'

module SchemaFuzzer
  # Partitions and inheritance
  module PostgresqlPartitions
    include PostgresqlTypes

    PARTITION_KEYS = [['integer', :number], ['date', :date], ['text', :text], ['bigint', :number], ['timestamptz', :timestamp], ['timestamp', :timestamp]].freeze
    PARTITION_FAMILIES = %i[number date text timestamp].freeze
    # Type that brings a sequence => the type of the column
    SERIAL_COLUMNS = { 'bigserial' => 'bigint', 'serial' => 'integer', 'smallserial' => 'smallint' }.freeze

    private

    def partitioned_table
      name = dice.name(:relation)
      columns, parts = new_columns(name, dice.between(1, 4))
      key = Column.new(dice.name(name), *dice.pick(PARTITION_KEYS))
      columns << key
      parts << "#{quote(key.name)} #{key.type}#{' NOT NULL' if dice.chance(50)}"
      strategy = dice.pick(%w[RANGE LIST HASH])
      return ranged_by_two(name, columns, parts, key) if strategy == 'RANGE' && dice.chance(20)

      keys = []
      if dice.chance(40)
        parts << "#{constraint_name(name)}PRIMARY KEY (#{quote(key.name)})"
        keys << [key]
      end
      parts.concat(check_parts(name, columns, partitioned: true))
      return unless add("CREATE TABLE #{quote(name)} (\n  ", parts.compact, "\n) PARTITION BY #{strategy} (#{partition_key(key, keys)})")

      partitioned = register(name, :partitioned, columns, keys)
      partitioned.partitioning = [strategy, key, []]
      dice.between(1, 3).times { partition_of(partitioned) }
    end

    # RANGE over two columns, with open bounds in the second one
    def ranged_by_two(name, columns, parts, key)
      second = Column.new(dice.name(name), 'integer', :number)
      parts << "#{quote(second.name)} integer"
      return unless add("CREATE TABLE #{quote(name)} (\n  ", parts, "\n) PARTITION BY RANGE (#{quote(key.name)}, #{quote(second.name)})")

      register(name, :table, columns + [second])
      2.times do |index|
        low, high = partition_values(key, index)
        add("CREATE TABLE #{quote(dice.name(:relation))} PARTITION OF #{quote(name)} FOR VALUES FROM (#{low}, #{dice.pick(%w[MINVALUE 5])}) TO (#{high}, MINVALUE)")
      end
    end

    def partition_key(key, keys)
      return quote(key.name) if keys.any? || dice.chance(75)

      case key.family
      when :text then dice.pick(["lower(#{quote(key.name)})", "#{quote(key.name)} COLLATE \"C\"", "#{quote(key.name)} text_pattern_ops"])
      when :number then "(#{quote(key.name)} + 1)"
      else quote(key.name)
      end
    end

    def partition
      parent = dice.pick(relations(:partitioned))
      partition_of(parent) if parent
    end

    def partition_of(parent)
      strategy, key, used = parent.partitioning
      bound = partition_bound(strategy, key, used)
      name = dice.name(:relation)
      columns = without_serials(parent.columns)
      created = dice.chance(35) ? attached_partition(name, parent, bound, columns) : declared_partition(name, parent, bound)
      @parents[register(name, :partition, columns, parent.keys)] = [parent] if created && relations(:partitioned).none? { |relation| relation.name == name }
    end

    def declared_partition(name, parent, bound)
      parts = check_parts(name, parent.columns, partitioned: true).compact
      column = dice.pick(parent.columns.reject(&:generated))
      parts << "#{quote(column.name)} WITH OPTIONS DEFAULT #{default_for(column.family)}" if column && dice.chance(20)
      open, close = parts.any? ? ["(\n  ", "\n) "] : ['', '']
      nested = nested_partitioning(parent) if dice.chance(20)
      options = ' WITH (fillfactor = 60)' if nested.nil? && dice.chance(10)
      created = add("CREATE TABLE #{quote(name)} PARTITION OF #{quote(parent.name)} #{open}", parts, "#{close}#{bound}#{nested&.first}#{options}")
      if created && nested
        relation = register(name, :partitioned, without_serials(parent.columns), parent.keys)
        relation.partitioning = [nested[1], nested[2], []]
        @parents[relation] = [parent]
      end
      created
    end

    def nested_partitioning(parent)
      key = parent.keys.first&.first || dice.pick(parent.columns.select { |column| PARTITION_FAMILIES.include?(column.family) && !column.generated })
      return unless key

      strategy = dice.pick(%w[RANGE LIST HASH])
      [" PARTITION BY #{strategy} (#{quote(key.name)})", strategy, key]
    end

    # CREATE TABLE ... (LIKE parent), then ATTACH: the same columns, but every object is created on its own. The copy of
    # another partition has its defaults, which can use its sequence
    #
    # @param columns [Array<Column>] Those of the parent. One that gets a sequence of its own becomes serial
    def attached_partition(name, parent, bound, columns)
      including = dice.pick(['INCLUDING ALL', 'INCLUDING DEFAULTS INCLUDING CONSTRAINTS INCLUDING GENERATED', 'INCLUDING CONSTRAINTS INCLUDING GENERATED'])
      model = dice.pick([parent, *relations(:partition).select { |relation| @parents[relation] == [parent] }])
      return false unless add("CREATE TABLE #{quote(name)} (LIKE #{quote(model.name)} #{including})")

      # Moved to the end: a partition may have the columns in another order than its parent
      moved = dice.pick(columns.reject(&:generated))
      own = SERIAL_COLUMNS.key(moved.type) if moved && dice.chance(60)
      add("ALTER TABLE #{quote(name)} DROP COLUMN #{quote(moved.name)}, ADD COLUMN #{quote(moved.name)} #{own || moved.type}") if own || (moved && dice.chance(40))
      moved.type = own if own
      add("ALTER TABLE #{quote(parent.name)} ATTACH PARTITION #{quote(name)} #{bound}")
    end

    # How an existing table becomes the first partition of its successor. The defaults of that use its sequences
    def partition_existing_table
      table = dice.pick(relations(:table).select { |relation| serial_columns(relation).any? && @parents[relation].nil? })
      key = table && dice.pick(table.columns.select { |column| PARTITION_FAMILIES.include?(column.family) && !column.generated })
      return unless key

      name = dice.name(:relation)
      including = dice.pick(['INCLUDING DEFAULTS', 'INCLUDING DEFAULTS INCLUDING CONSTRAINTS INCLUDING GENERATED'])
      return unless add("CREATE TABLE #{quote(name)} (LIKE #{quote(table.name)} #{including}) PARTITION BY LIST (#{quote(key.name)})")

      parent = register(name, :partitioned, without_serials(table.columns), [])
      parent.partitioning = ['LIST', key, []]
      return unless add("ALTER TABLE #{quote(name)} ATTACH PARTITION #{quote(table.name)} #{partition_bound(*parent.partitioning)}")

      table.kind = :partition
      @parents[table] = [parent]
    end

    # A partition uses the sequences of its parent
    def without_serials(columns)
      columns.map { |column| column.dup.tap { |copy| copy.type = SERIAL_COLUMNS.fetch(copy.type, copy.type) } }
    end

    def partition_bound(strategy, key, used)
      return 'DEFAULT' if strategy != 'HASH' && dice.chance(12)

      index = used.size
      used << index
      values = partition_values(key, index)
      case strategy
      when 'HASH' then "FOR VALUES WITH (modulus 8, remainder #{index % 8})"
      when 'LIST' then "FOR VALUES IN (#{values.first}#{', NULL' if index.zero? && dice.chance(30)})"
      else "FOR VALUES FROM (#{index.zero? && dice.chance(40) ? 'MINVALUE' : values.first}) TO (#{values.last})"
      end
    end

    # Bounds that grow with the index, so that ranges do not overlap
    def partition_values(key, index)
      case key.family
      when :date then ["'#{2020 + index}-01-01'", "'#{2021 + index}-01-01'"]
      # The server prints them in the time zone and date style of the session
      when :timestamp then ["'#{2020 + index}-01-01 00:00:00+00'", "'#{2021 + index}-01-01 00:00:00+00'"]
      when :text then [index, index + 1].map { |number| plain_literal(format("%03d it's, x", number)) }
      else [index * 10, (index * 10) + 10].map(&:to_s)
      end
    end

    def inherited_table
      # The copy of a NOT VALID constraint is valid in the empty child, but not after a reload
      parents = dice.some(relations(:table).reject { |relation| lineage(relation).intersect?(@unvalidated) }, 1, 2)
      return if parents.empty?

      name = dice.name(:relation)
      columns, parts = new_columns(name, dice.between(0, 2))
      # Repeating a parent's column merges both definitions
      merged = dice.pick(parents.first.columns.reject(&:generated))
      parts << "#{quote(merged.name)} #{merged.type.sub('serial', 'int')} DEFAULT #{default_for(merged.family)}" if merged && dice.chance(25)
      return unless add("CREATE TABLE #{quote(name)} (", parts, ") INHERITS (#{quote_all(parents.map(&:name))})")

      @parents[register(name, :table, parents.flat_map(&:columns).uniq(&:name).map(&:dup) + columns)] = parents
    end

    # The relation and everything it inherits from
    def lineage(relation) = [relation, *@parents[relation]&.flat_map { |parent| lineage(parent) }]

    # The table stays, with every column and constraint of its own
    def detach
      partition = dice.pick(relations(:partition))
      parent = partition && relations(:partitioned).find { |candidate| candidate.keys.equal?(partition.keys) }
      # Detaching a referenced partition breaks the key of partitions that refer to it, a bug of PostgreSQL
      return if parent.nil? || @referenced.include?(partition)

      partition.kind = :table if add("ALTER TABLE #{quote(parent.name)} DETACH PARTITION #{quote(partition.name)}")
    end
  end
end
