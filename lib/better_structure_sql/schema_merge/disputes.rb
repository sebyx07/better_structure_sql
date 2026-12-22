# frozen_string_literal: true

require_relative 'changes'
require_relative 'names'
require_relative 'touched_names'

module BetterStructureSql
  class SchemaMerge
    # Finds the statements that are fine on their own side and may be wrong in the merged dump
    #
    # Seven rules, all by name. A statement that only looks like a case of one is a conflict too.
    class Disputes
      # Types whose names have to differ, by database. PostgreSQL and SQLite allow a trigger of one name on two tables, MySQL does not
      NAMESPACES = {
        postgresql: [['table', 'view', 'materialized view', 'sequence', 'index', 'type', 'domain'], Names::ROUTINES, ['sequence owner']],
        mysql: [%w[table view sequence], ['foreign key'], ['trigger'], ['procedure'], ['function'], ['event']],
        sqlite: [%w[table view index], ['trigger']]
      }.freeze
      # Constraints of a table that take part in them
      CONSTRAINT_NAMESPACES = { postgresql: [0, /\A(?:CONSTRAINT .* (?:UNIQUE|EXCLUDE)|(?:CONSTRAINT .* )?PRIMARY KEY)\b/m], mysql: [1, /\ACONSTRAINT /] }.freeze
      # Types one object can move between
      KINDS = { 'view' => 'table', 'materialized view' => 'table', 'domain' => 'type', 'procedure' => 'function', 'aggregate' => 'function' }.freeze

      # Types that matter to the other tables of an inheritance tree
      INHERITED = %w[table partition constraint index].freeze
      # What two indexes on the same columns can differ in
      INDEX_OPTIONS = / (?:(?:ASC|DESC|NULLS (?:FIRST|LAST))\b|INCLUDE \([^)]*\))/
      # Types that a policy can use, and that show other rows with another text
      QUERIES = [*Names::ROUTINES, 'view', 'materialized view'].freeze
      # Stands among the words of a policy that may use whole rows. No name is a word with a space
      WHOLE_ROWS = Set['whole rows'].freeze
      GENERATED = /\bGENERATED ALWAYS AS \(/
      # The same for what gives a policy the values it compares
      VALUES = %w[type domain sequence collation].freeze
      # Types that decide together who sees which rows of a table
      ROW_SECURITY = ['policy', 'row level security', 'forced row level security'].freeze
      INHERITANCE = /\b(?:PARTITION OF|INHERITS \()\s*(#{SchemaDiff::ObjectKey::NAME}(?:, #{SchemaDiff::ObjectKey::NAME})*)/

      # @param lists [ThreeWay] The statements of the three dumps
      # @param order [Array] Their keys in the order of the merged dump
      # @param dialect [Symbol] :postgresql, :mysql or :sqlite
      def initialize(lists, order, dialect)
        @lists = lists
        @order = order
        @dialect = dialect
        @sides = [lists.ours, lists.theirs].map { |side| Changes.new(lists.base, side, dialect) }
        @own = [lists.ours, lists.theirs].map { |side| Changes.new(agreed, side, dialect) }
        @disputes = {}
      end

      # @return [Hash<Array, String>] Key of a statement => what is wrong with it
      def to_h
        @sides.zip(@own).permutation(2) { |(side, _), (_, other)| touched_names(side, other) }
        @sides.permutation(2) do |side, other|
          new_names_for_old(side, other)
          kept_sequences(side, other)
        end
        same_names
        same_inheritance_tree
        [@lists.ours, @lists.theirs].permutation(2) { |side, other| broken_order(side, other) if (@order & side.keys) != side.keys }
        same_row_security
        equal_indexes
        @disputes
      end

      private

      def dispute(entry, reason)
        @disputes[entry.key] ||= reason
      end

      # The base with what both sides did alike: whatever one of them has goes together with that
      def agreed
        @agreed ||= begin
          alike = @lists.ours.select { |key, entry| @lists.theirs[key]&.text == entry.text }
          @lists.base.select { |key, _entry| @lists.ours.key?(key) || @lists.theirs.key?(key) }.merge(alike)
        end
      end

      # 1. What one side wrote names something the other side took away or changed, alone. When both wrote it, nobody
      # can tell what came first
      def touched_names(side, other)
        uses = side.written.flat_map { |written| written.words.to_a }.tally
        anywhere, by_word = TouchedNames.new(other, @dialect, relatives).to_a.partition { |touched| touched.words.empty? }
        by_word = by_word.group_by { |touched| touched.words.min_by { |word| uses.fetch(word, 0) } }

        side.written.each do |written|
          candidates = anywhere + written.words.flat_map { |word| by_word.fetch(word, []) }
          touched = candidates.find { |candidate| candidate.words <= written.words && (candidate.only.nil? || candidate.only.include?(written.entry.object.object_type)) }
          dispute(written.entry, "the other side changed #{touched.name}") if touched
        end
      end

      # 2. An object is gone and one of its kind is new, or not what it was: it may be the same one under another
      # name. Then the other side cannot have removed it as well, nor added one with the new name
      def new_names_for_old(side, other)
        others = by_kind(other)
        by_kind(side).each do |kind, lists|
          gone, new, reshaped = lists
          other_gone, other_new, = others[kind]
          next if gone.empty? || lists.map { |entries| entries.map(&:text) } == others[kind].map { |entries| entries.map(&:text) }

          renamed = common_key?(new, other_new) ? new : []
          renamed = new + reshaped if common_key?(gone, other_gone)
          renamed.each { |entry| dispute(entry, "it may be #{gone.first.object.name} under a new name, and the other side removed or added the same") }
        end
      end

      # @return [Hash<String, Array>] What a side removed, added and reshaped, by kind
      def by_kind(side)
        lists = [side.removed, side.added, side.reshaped].map { |entries| entries.group_by { |entry| kind(entry) } }
        kinds = lists.flat_map(&:keys).index_with { |kind| lists.map { |entries| entries.fetch(kind, []) } }
        kinds.tap { kinds.default = [[], [], []] }
      end

      def common_key?(entries, others) = entries.map(&:key).intersect?(others.map(&:key))

      def kind(entry)
        KINDS.fetch(entry.object.object_type, entry.object.object_type)
      end

      # A sequence goes with the column that owns it, except when the other side took it from the column first
      def kept_sequences(side, other)
        gone = other.removed.to_set(&:key)
        side.removed.each do |entry|
          sequence = side.side[[SchemaDiff::ObjectKey.new('sequence', entry.object.name), nil, 1]] if entry.object.object_type == 'sequence owner'
          dispute(sequence, 'the other side removed it with the column that owned it') if sequence && gone.include?(sequence.key)
        end
      end

      # 3. Both sides added something of the same name
      def same_names
        ours, theirs = @own.map do |side|
          side.written.map(&:entry).flat_map { |entry| new_names(side, entry).map { |name| [name, entry] } }.group_by(&:first)
        end
        (ours.keys & theirs.keys).each do |name|
          entries = [*ours[name], *theirs[name]].map(&:last).uniq(&:key)
          entries.each { |entry| dispute(entry, "both sides added #{name.last}") } if entries.many?
        end
      end

      def new_names(side, entry)
        return constraint_names(side, entry) + sequence_names(side, entry) + own_name(side, entry) if entry.object.object_type == 'table'

        own_name(side, entry)
      end

      def own_name(side, entry)
        namespace = NAMESPACES.fetch(@dialect).find { |types| types.include?(entry.object.object_type) } || names_of_table(entry.object)
        namespace && side.new?(entry) ? [[namespace, Names.bare(entry.object).downcase]] : []
      end

      # The indexes of a table have different names, MySQL ignores case there, and so have the constraints of a table
      # in PostgreSQL. It also copies a trigger to the partitions of a table
      def names_of_table(object)
        table = Names.words(object.name.split(' on ').last)
        case object.object_type
        when 'foreign key', 'constraint' then table if @dialect == :postgresql
        when 'index' then table
        when 'trigger' then relatives[table]&.first
        end
      end

      # PostgreSQL has an index for some constraints, with the name of the constraint. In MySQL two tables cannot have a
      # constraint of one name
      def constraint_names(side, entry)
        namespace, pattern = CONSTRAINT_NAMESPACES[@dialect]
        return [] unless namespace

        side.new_elements(entry).reject(&:column?).flat_map do |element|
          namespaces = [Names.words(entry.object.name), *([NAMESPACES.fetch(@dialect)[namespace]] if element.text.match?(pattern))]
          namespaces.map { |names| [names, (element.name || "#{Names.bare(entry.object)}_pkey").downcase] }
        end
      end

      # PostgreSQL: the sequence of an identity column, when it was given a name
      def sequence_names(side, entry)
        side.new_elements(entry).filter_map do |element|
          name = element.text[/\bSEQUENCE NAME (#{SchemaDiff::ObjectKey::NAME})/o, 1] if @dialect == :postgresql && element.column?
          [NAMESPACES.fetch(@dialect).first, SchemaDiff::ObjectKey.unquoted(name).downcase] if name
        end
      end

      # 4. What a table has goes to the tables that inherit it, and two partitions may overlap. An index of a
      # partitioned table takes in those its partitions have
      def same_inheritance_tree
        ours, theirs = @own.map { |side| written_trees(side) }
        (ours.keys & theirs.keys).each do |tree|
          tables = ours[tree].merge(theirs[tree]) { |_table, mine, others| mine + others }
          tables.each_value { |entries| entries.each { |entry| dispute(entry, 'both sides changed its inheritance tree') } } if tables.many?
        end
      end

      # @return [Hash<Array, Hash>] First table of an inheritance tree, and whether it is about indexes => what the
      #   side wrote about its tables, by the words of the table
      def written_trees(side)
        side.written.each_with_object({}) do |written, trees|
          type = written.entry.object.object_type
          next unless INHERITED.include?(type)

          table = Names.words(written.entry.object.name.split(' on ').last)
          tree = relatives[table] or next
          ((trees[[tree.first, type == 'index']] ||= {})[table] ||= []) << written.entry
        end
      end

      # @return [Hash<Set, Array<Set>>] Tables by the words of their name => all tables of their inheritance tree
      def relatives
        @relatives ||= [@lists.base, @lists.ours, @lists.theirs].flat_map(&:values).each_with_object({}) do |entry, trees|
          names = related_names(entry).map { |name| Names.words(name) }
          next unless names.many?

          tree, *others = names.filter_map { |name| trees[name] }.uniq(&:object_id).sort_by { |known| -known.size }
          tree ||= []
          [*others.flatten(1), *names.reject { |name| trees.key?(name) }].uniq.each do |name|
            tree << name
            trees[name] = tree
          end
        end
      end

      def related_names(entry)
        case entry.object.object_type
        when 'table' then [entry.object.name, *entry.text.scan(INHERITANCE).flatten.flat_map { |names| names.scan(/#{SchemaDiff::ObjectKey::NAME}/o) }]
        when 'partition' then entry.object.name.split(' on ')
        else []
        end
      end

      # 5. A statement stands before one it names, because the other side has them in another order
      def broken_order(side, other)
        merged, others = [@order, other.keys].map { |keys| keys.each_with_index.to_h }
        words_of = side.transform_values { |entry| Names.words(entry.text) }
        uses = words_of.each_value.flat_map(&:to_a).tally
        before = {}
        last = -1
        side.each do |key, entry|
          # Otherwise everything before it stays there
          if merged[key] < last && text_kept?(entry, other)
            words = words_of[key]
            needed = words.flat_map { |word| before.fetch(word, []) }.find do |name, candidate|
              merged[candidate.key] > merged[key] && name <= words && !gone?(candidate, other) && !free?(entry, candidate, other, others)
            end
            dispute(other[key]&.text == entry.text ? needed.last : entry, "it would stand before #{needed.last.object.name}") if needed
          end
          last = [last, merged[key]].max
          name = Names.words_of(entry.object)
          (before[name.min_by { |word| uses.fetch(word, 0) }] ||= []) << [name, entry] if name.any? && TouchedNames::NAMED.include?(entry.object.object_type)
        end
      end

      # 6. Both sides changed who sees the rows of a table, and may count on what the other one took away. One of two
      # equal policies that each side dropped, for example: together they would leave none
      def same_row_security
        ours, theirs = @own.map do |side|
          [*side.removed, *side.added, *side.changed.map(&:last)].each_with_object({}) do |entry, tables|
            secured_tables(side, entry).each { |table| (tables[table] ||= []) << entry }
          end
        end
        (ours.keys & theirs.keys).each do |table|
          [*ours[table], *theirs[table]].each { |entry| dispute(entry, 'both sides changed who sees which rows of one table') }
        end
      end

      # The tables whose rows a statement can show or hide: a policy also does what the functions and views
      # in it do, and those they use, and it sees of another table what the policies there let through
      def secured_tables(side, entry)
        case entry.object.object_type
        when *ROW_SECURITY then [table_of(entry), *tables_secured_with(table_of(entry))].uniq
        # A function may put together the name it calls, for EXECUTE
        when *QUERIES then [Names.words_of(entry.object), Set['execute']].flat_map { |name| tables_secured_with(name) }.uniq
        when *VALUES then tables_secured_with(Names.words_of(entry.object))
        when 'table' then side.new?(entry) ? [] : tables_secured_with_columns(side, entry)
        else []
        end
      end

      # The tables with a policy that uses a column of the table that is not what it was, or whole rows of it: then
      # new columns count, too
      def tables_secured_with_columns(side, table)
        names = side.changed_columns(table).map { |column| Names.words(column.name) }
        [WHOLE_ROWS, *names].flat_map { |words| tables_secured_with(table_of(table) | words) }.uniq
      end

      # The tables with a policy that uses the name
      def tables_secured_with(name)
        name.map { |word| policies.fetch(word, []) }.min_by(&:size).to_a.select { |_table, words| name <= words }.map(&:first).uniq
      end

      # @return [Hash<String, Array<Array(Set, Set)>>] Word => tables whose policies use it, directly or through others,
      #   with all words of these policies
      def policies
        @policies ||= queries.values.flatten(1).filter_map { |name, _words, policy| name if policy }.uniq.each_with_object({}) do |table, policies|
          words = with_used(table.dup)
          words.each { |word| (policies[word] ||= []) << [table, words] }
        end
      end

      # The words, and those of all functions and views with these names, of the policies and generated columns of
      # these tables, and so on
      def with_used(words)
        queue = words.to_a
        queue.each do |word|
          queries.fetch(word, []).each { |name, inner| inner.each { |other| queue << other if words.add?(other) } if name <= words }
        end
        words
      end

      # @return [Hash<String, Array<Array(Set, Set, Boolean)>>] Word => name and words of the functions and views with that
      #   word in their name, and of policies and generated columns, which go by the name of their table
      def queries
        @queries ||= [@lists.base, @lists.ours, @lists.theirs].flat_map(&:values).each_with_object({}) do |entry, queries|
          query = query_of(entry) or next
          query.first.each { |word| (queries[word] ||= []) << query }
        end
      end

      def query_of(entry)
        case entry.object.object_type
        when 'policy' then [table_of(entry), words_and_rows(entry), true]
        when 'table' then [table_of(entry), generated_words(entry), false] if entry.text.match?(GENERATED)
        when *QUERIES then [Names.words_of(entry.object), words_and_rows(entry), false]
        end
      end

      # PostgreSQL prints the whole row of a table as "users.*", and names the columns of a NATURAL JOIN. The body of
      # a function is as it was written, so anything may be in there
      def words_and_rows(entry)
        words = Names.words(entry.text)
        Names::ROUTINES.include?(entry.object.object_type) || entry.text.include?('.*') ? words | WHOLE_ROWS : words
      end

      def generated_words(table)
        elements = @sides.first.elements(table) or return Names.words(table.text)

        elements.map(&:text).grep(GENERATED).map { |text| Names.words(text) }.reduce(Set[], :|)
      end

      def table_of(entry) = Names.words(entry.object.name.split(' on ').last)

      # 7. Each side dropped another one of two indexes on the same columns, and may count on the one it kept, as a
      # foreign key does. MySQL only needs one that starts with its columns
      def equal_indexes
        columns = @dialect == :mysql ? /\([^,)]*/ : /\(.*/m # those of a foreign key may stand in another order
        ours, theirs = @own.map do |side|
          side.removed.select { |entry| entry.object.object_type == 'index' }.group_by { |entry| [table_of(entry), Names.words(entry.text[columns].to_s.gsub(INDEX_OPTIONS, ''))] }
        end
        (ours.keys & theirs.keys).each do |index|
          [*ours[index], *theirs[index]].each { |entry| dispute(entry, 'the other side dropped an equal one') }
        end
      end

      # Whether the merged dump has the statement as this side wrote it
      def text_kept?(entry, other)
        entry.text != @lists.base[entry.key]&.text || other[entry.key]&.text == entry.text
      end

      def gone?(entry, other)
        @lists.base.key?(entry.key) && !other.key?(entry.key)
      end

      # Whether the other side has the same statement before the one it seems to need
      def free?(entry, candidate, other, others)
        other[entry.key]&.text == entry.text && others.key?(candidate.key) && others[entry.key] < others[candidate.key]
      end
    end
  end
end
