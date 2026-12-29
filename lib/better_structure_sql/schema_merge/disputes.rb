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
      # Up to its first quoted name
      INDEX_NAME = /\A[^"`(]*(?:#{SchemaDiff::ObjectKey::QUOTED_IDENTIFIER})/
      INDEX_COLUMNS = /\((?:[^()]++|\((?:[^()]++|\([^()]*\))*\))*\)/
      INDEX_ORDER = / (?:ASC|DESC|NULLS (?:FIRST|LAST))\b/
      # Types that a policy can use, and that show other rows with another text
      QUERIES = [*Names::ROUTINES, 'view', 'materialized view'].freeze
      # Stand among the words of a policy that uses whole rows, and of one that calls a function, which may. No name is
      # a word with a space
      WHOLE_ROWS = Set['whole rows'].freeze
      COMPARES_ROWS = /\.\s*\*|\b(?:NATURAL|INTERSECT|EXCEPT)\b/i
      FREE_TEXT = Set['free text'].freeze
      # The same, and what gives a policy the values it compares
      USED_BY_POLICIES = [*QUERIES, 'type', 'domain', 'sequence', 'collation'].freeze
      # Types that decide together who sees which rows of a table
      ROW_SECURITY = ['policy', 'row level security', 'forced row level security'].freeze
      DUMP_AGAIN = 'Take either side, migrate and dump again'
      INHERITANCE = /\b(?:PARTITION OF|INHERITS \()\s*(#{SchemaDiff::ObjectKey::NAME}(?:, #{SchemaDiff::ObjectKey::NAME})*)/

      # Why a statement has to stand before others
      #
      # entry:    the statement
      # words:    what a statement holds that needs it
      # sequence: name of the sequence that the table creates, nil when it is about the object itself
      # lost:     whether the other side has a statement for that sequence which the merge drops
      Need = Data.define(:entry, :words, :sequence, :lost) do
        def initialize(entry:, words:, sequence: nil, lost: false) = super
      end
      private_constant :Need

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
          alike = @lists.ours.select { |key, entry| @lists.theirs[key]&.text == entry.text && !replaced_on_one_side?(key) }
          @lists.base.select { |key, _entry| @lists.ours.key?(key) || @lists.theirs.key?(key) }.merge(alike)
        end
      end

      # A new table with the name of the old one may look like the old one after the changes of the other side
      def replaced_on_one_side?(key)
        old = @lists.base[key]
        old && old.object.object_type == 'table' && old.text != @lists.ours[key]&.text && @sides.one? { |side| side.taken_over?(old) }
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
          sequence = side.side[owned_sequence(entry)] if entry.object.object_type == 'sequence owner'
          dispute(sequence, 'the other side removed it with the column that owned it') if sequence && gone.include?(sequence.key)
        end
        # In the base it was the one of a serial column, which nobody has to say who owns
        side.added.each do |entry|
          sequence = other.side[owned_sequence(entry)] if entry.object.object_type == 'sequence owner' && !other.side.key?(entry.key)
          dispute(entry, 'the other side took the sequence from the column') if sequence && other.new?(sequence)
        end
      end

      def owned_sequence(entry) = [SchemaDiff::ObjectKey.new('sequence', entry.object.name), nil, 1]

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

      # PostgreSQL: the sequences of serial and identity columns. The server gives one another name when that is taken
      def sequence_names(side, entry)
        side.sequences(entry, side.new_elements(entry)).map { |name| [NAMESPACES.fetch(@dialect).first, name.downcase] }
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

      # 5. A statement stands before one it needs, because the other side has them in another order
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
            needed = words.flat_map { |word| before.fetch(word, []) }.find do |need|
              merged[need.entry.key] > merged[key] && need.words <= words && !gone?(need.entry, other) && (need.lost || !free?(entry, need.entry, other, others))
            end
            misplaced(entry, needed, other) if needed
          end
          last = [last, merged[key]].max
          next unless TouchedNames::NAMED.include?(entry.object.object_type)

          needs(entry, other).each { |need| (before[need.words.min_by { |word| uses.fetch(word, 0) }] ||= []) << need }
        end
      end

      # What others need a statement for: the object, and the sequences of the serial and identity columns of a table
      #
      # @return [Array<Need>]
      def needs(entry, other)
        needs = [Need.new(entry:, words: Names.words_of(entry.object))]
        needs.concat(sequence_needs(entry, other)) if entry.object.object_type == 'table'
        needs.select { |need| need.words.any? }
      end

      # Not those that the other side alone creates with a statement of its own, which stands in front of all tables. When
      # the base has that statement as well, the merge drops it, because this side has a serial column instead
      def sequence_needs(entry, other)
        changes = @sides.first
        changes.sequences(entry, changes.elements(entry).to_a).filter_map do |name|
          key = [SchemaDiff::ObjectKey.for_name('sequence', name), nil, 1]
          Need.new(entry:, words: Names.words(name), sequence: name, lost: other.key?(key)) unless other.key?(key) && !@lists.base.key?(key)
        end
      end

      # In conflict is the statement that this side changed. When both have the same one, it is what that needs
      def misplaced(entry, needed, other)
        user, owner = [entry, needed.entry].map { |statement| "#{statement.object.object_type} #{statement.object.name}" }
        if other[entry.key]&.text == entry.text
          dispute(needed.entry, "#{user} needs #{needed.sequence ? "its sequence #{needed.sequence}" : 'it'} and would stand before it. #{DUMP_AGAIN}")
        else
          dispute(entry, "it needs #{"the sequence #{needed.sequence} of " if needed.sequence}#{owner} and would stand before it. #{DUMP_AGAIN}")
        end
      end

      # 6. Both sides changed who sees the rows of a table, and may count on what the other one took away. One of two
      # equal policies that each side dropped, for example: together they would leave none
      def same_row_security
        ours, theirs = @own.map do |side|
          [*side.removed, *side.added, *side.changed.map(&:last)].each_with_object({}) do |entry, tables|
            secured_tables(side, entry).each { |table, certain| (tables[table] ||= []) << [entry, certain] }
          end
        end
        (ours.keys & theirs.keys).each do |table|
          changes = [*ours[table], *theirs[table]]
          # Two new columns, for example, are no reason alone when only a function may read them
          changes.map(&:first).each { |entry| dispute(entry, 'both sides changed who sees which rows of one table') } if changes.any?(&:last)
        end
      end

      # The tables whose rows a statement can show or hide: a policy also depends on the functions, views and types it
      # uses, on those they use, and on the types and policies of the tables it reads
      #
      # @return [Array<Array(Set, Boolean)>] Table, and whether a policy surely uses what changed. It may also call a
      #   function that reads whole rows with a new column in them, or one with EXECUTE, which may use anything
      def secured_tables(side, entry)
        type = entry.object.object_type
        return [] unless type == 'table' || ROW_SECURITY.include?(type) || USED_BY_POLICIES.include?(type)

        possible = tables_secured_with(Set['execute'])
        possible |= tables_secured_with(table_of(entry) | FREE_TEXT) if type == 'table' && !side.new?(entry)
        certain = names_for_policies(side, entry).flat_map { |name| tables_secured_with(name) }
        certain << table_of(entry) if ROW_SECURITY.include?(type)
        certain.uniq.map { |table| [table, true] } + (possible - certain).map { |table| [table, false] }
      end

      # @return [Array<Set<String>>] Words by which a policy, or something it uses, names what changed
      def names_for_policies(side, entry)
        case entry.object.object_type
        when 'table' then side.new?(entry) ? [] : [WHOLE_ROWS, *side.changed_columns(entry).map { |column| Names.words(column.name) }].map { |words| table_of(entry) | words }
        when *ROW_SECURITY then [table_of(entry)]
        else [Names.words_of(entry.object)]
        end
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

      # The words, and those of all functions and views with these names, of the columns and policies of these
      # tables, and so on
      def with_used(words)
        queue = words.to_a
        queue.each do |word|
          queries.fetch(word, []).each { |name, inner| inner.each { |other| queue << other if words.add?(other) } if name <= words }
        end
        words
      end

      # @return [Hash<String, Array<Array(Set, Set, Boolean)>>] Word => name and words of the functions and views with that
      #   word in their name, and of tables and their policies, which go by the name of the table
      def queries
        @queries ||= [@lists.base, @lists.ours, @lists.theirs].flat_map(&:values).each_with_object({}) do |entry, queries|
          query = query_of(entry) or next
          query.first.each { |word| (queries[word] ||= []) << query }
        end
      end

      def query_of(entry)
        case entry.object.object_type
        when 'policy' then [table_of(entry), words_and_rows(entry), true]
        when 'table' then [table_of(entry), words_in_columns(entry), false]
        when *QUERIES then [Names.words_of(entry.object), words_and_rows(entry), false]
        end
      end

      # The types and expressions of a table. The names of its columns say nothing about who uses them
      def words_in_columns(table)
        elements = @sides.first.elements(table) or return Names.words(table.text)

        elements.select(&:column?).map { |column| Names.words(column.text.sub(/\A#{SchemaDiff::ObjectKey::IDENTIFIER}/o, '')) }.reduce(Set[], :merge)
      end

      # PostgreSQL prints the whole row of a table as "users.*", and names the columns of a NATURAL JOIN. The body of
      # a function is as it was written, so anything may be in there
      def words_and_rows(entry)
        words = Names.words(entry.text)
        words |= WHOLE_ROWS if entry.text.match?(COMPARES_ROWS)
        Names::ROUTINES.include?(entry.object.object_type) ? words | FREE_TEXT : words
      end

      def table_of(entry) = Names.words(entry.object.name.split(' on ').last)

      # 7. Each side dropped another one of two indexes on the same columns, and may count on the one it kept, as a
      # foreign key does. MySQL only needs one that starts with its columns
      def equal_indexes
        columns = @dialect == :mysql ? /\([^,)]*/ : INDEX_COLUMNS # those of a foreign key may stand in another order
        ours, theirs = @own.map do |side|
          side.removed.select { |entry| entry.object.object_type == 'index' }.group_by { |entry| [table_of(entry), Names.words(entry.text.sub(INDEX_NAME, '')[columns].to_s.gsub(INDEX_ORDER, ''))] }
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
