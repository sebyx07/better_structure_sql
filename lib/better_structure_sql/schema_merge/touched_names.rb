# frozen_string_literal: true

require_relative 'names'

module BetterStructureSql
  class SchemaMerge
    # The names one side took away or gave another meaning: what the other side wrote must not use them
    class TouchedNames
      # words: what a statement that uses the name holds
      # only:  the types of statements it matters to, nil for all
      Touched = Data.define(:name, :words, :only) do
        def initialize(name:, words:, only: nil) = super
      end

      # Code that is read under the settings at the top of the dump
      STORED_CODE = [*Names::ROUTINES, 'view', 'trigger', 'event'].freeze
      QUERIES = [*STORED_CODE, 'materialized view', 'policy', 'rule'].freeze
      # NOT NULL and DEFAULT of a column matter to keys, foreign keys and partitions, not to what reads the column
      COLUMN_OPTIONS = /\s(?:CONSTRAINT\s\S+\s)?(?:NOT NULL|DEFAULT)\b.*/m
      OPTION_USERS = ['table', 'partition', 'foreign key'].freeze

      # What other objects can be built on, besides tables
      BUILDERS = ['view', 'materialized view', 'type', 'domain', *Names::ROUTINES].freeze
      # What has a name that others use
      NAMED = [
        'table', 'sequence', 'trigger', 'rule', 'policy', 'statistics', 'constraint', 'foreign key', 'event', 'collation',
        'text search dictionary', 'text search configuration', *BUILDERS
      ].freeze

      # A serial column creates its sequence with the table: too late for whoever else needs it
      SEQUENCE_USERS = ['table setting', 'partition', *NAMED].freeze

      PRIMARY_KEY = /\bPRIMARY\s+KEY\b/i
      KEY = /\A(?:CONSTRAINT\s.*?\s)?(?:PRIMARY KEY|UNIQUE)\b/im
      # Everything before the body of a PostgreSQL function
      SIGNATURE = /\A.*?(?=^AS \$)/m

      # @param changes [Changes] What the side did
      # @param dialect [Symbol] :postgresql, :mysql or :sqlite
      # @param relatives [Hash<Set, Array<Set>>] Tables by the words of their name => the tables of their inheritance tree
      def initialize(changes, dialect, relatives)
        @changes = changes
        @dialect = dialect
        @relatives = relatives
      end

      # @return [Array<Touched>] Also what is built on such a name: a view may show the column under another one
      def to_a
        taken = [*@changes.removed.map { |entry| [entry, nil] }, *@changes.changed].flat_map { |old, new| taken(old, new) }
        [*with_what_is_built_on(taken), *@changes.changed.flat_map { |old, new| new_columns(old, new) }, *overloads, *(new_keys if @dialect == :mysql)]
      end

      private

      def taken(old, new)
        case old.object.object_type
        when 'extension' then [named(old).with(words: Set[])] # nothing in a dump tells what an extension provides
        when 'setting' then [named(old).with(words: Set[], only: STORED_CODE)]
        # MySQL needs one for a column that is AUTO_INCREMENT, and SQLite has the foreign keys in the tables
        when 'index' then [named(old), *indexed_columns(old).map { |touched| @dialect == :postgresql ? touched : touched.with(only: [*touched.only, 'table']) }]
        when 'table' then new && !@changes.taken_over?(old) ? taken_elements(old, new) : [named(old), *lost_sequences(old, @changes.elements(old), [])]
        when 'type' then new && labels(old).any? && labels(old) == labels(new) & labels(old) ? [] : [named(old)]
        when *Names::ROUTINES then new && old.text[SIGNATURE] && old.text[SIGNATURE] == new.text[SIGNATURE] ? [] : [named(old)]
        when 'sequence' then new.nil? && serial_sequences.include?(old.object) ? [named(old).with(only: SEQUENCE_USERS)] : [named(old)]
        when *NAMED then [named(old)]
        else []
        end
      end

      # A new label of an enum takes nothing away
      def labels(type)
        type.text.match?(/\bAS ENUM\b/) ? type.text.scan(/'(?:[^']|'')*'/) : []
      end

      def named(entry)
        Touched.new(name: "#{entry.object.object_type} #{entry.object.name}", words: Names.words_of(entry.object))
      end

      def taken_elements(old, new)
        gone = @changes.lost(old, new) or return [named(old)]

        now = @changes.elements(new).index_by(&:key)
        # REFERENCES may leave out the column in SQLite, and means the primary key
        referenced = named(old).with(only: ['table']) if @dialect == :sqlite && gone.any? { |element| element.text.match?(PRIMARY_KEY) }
        kept = @changes.sequences(new, now.values)
        [*referenced, *lost_sequences(old, gone, kept)] + gone.flat_map do |element|
          next key_columns(element).push(*element.name).flat_map { |name| part_of(old, name) } unless element.column?

          part_of(old, element.name).map { |touched| same_but_options?(element, now[element.key]) ? touched.with(only: OPTION_USERS) : touched }
        end
      end

      # Those of serial and identity columns, unless a statement of its own creates the sequence now
      def lost_sequences(table, elements, kept)
        (@changes.sequences(table, elements.to_a) - kept).map { |name| sequence(name) }.reject { |object| @changes.side.key?([object, nil, 1]) }
                                                         .map { |object| Touched.new(name: "sequence #{object.name}", words: Names.words(object.name)) }
      end

      # @return [Set<SchemaDiff::ObjectKey>] Sequences this side has without a statement for them
      def serial_sequences
        @serial_sequences ||= @changes.side.each_value.select { |entry| entry.object.object_type == 'table' }
                                      .flat_map { |entry| @changes.sequences(entry, @changes.elements(entry).to_a) }.to_set { |name| sequence(name) }
      end

      def sequence(name) = SchemaDiff::ObjectKey.of(%(CREATE SEQUENCE "#{name.gsub('"', '""')}"), @dialect)

      def same_but_options?(element, other)
        other && @dialect != :sqlite && element.text.sub(COLUMN_OPTIONS, '') == other.text.sub(COLUMN_OPTIONS, '')
      end

      # A part of a table, and of every table that inherits it
      def part_of(table, name)
        words = Names.words(table.object.name)
        @relatives.fetch(words, [words]).map { |relative| Touched.new(name: "#{table.object.name}.#{name}", words: relative | Names.words(name)) }
      end

      # A foreign key needs a unique key, a query can group by one. Both name its columns, not the key
      def key_columns(element)
        element.text.match?(KEY) ? Names.words(element.text[/\(.*\)/m].to_s).to_a : []
      end

      # What is new has no old users, with three exceptions. A query may name a column of another table, which is
      # ambiguous now
      def new_columns(old, new)
        before, now = [old, new].map { |entry| @changes.elements(entry) }
        return [] unless before && now

        known = before.map(&:key)
        now.select { |element| element.column? && known.exclude?(element.key) }.flat_map do |element|
          part_of(new, element.name).map { |touched| touched.with(only: QUERIES) }
        end
      end

      # A call may fit two functions of one name now
      def overloads
        routines = @changes.side.values.select { |entry| Names::ROUTINES.include?(entry.object.object_type) }
        new, known = routines.partition { |entry| @changes.new?(entry) }
        names = known.to_set { |entry| Names.bare(entry.object) }
        new.select { |entry| names.include?(Names.bare(entry.object)) }.map { |entry| named(entry) }.uniq(&:words)
      end

      # And MySQL makes or drops the index of a foreign key depending on the others
      def new_keys
        @changes.written.map(&:entry).flat_map do |entry|
          next indexed_columns(entry) if entry.object.object_type == 'index'
          next [] if @changes.new?(entry)

          @changes.new_elements(entry).reject(&:column?).flat_map { |key| key_columns(key) }.map { |column| index_on(entry.object.name, column) }
        end
      end

      def indexed_columns(entry)
        table = entry.object.name.split(' on ', 2).last
        Names.words(entry.text[/\(.*/m].to_s).map { |column| index_on(table, column) }
      end

      def index_on(table, column)
        Touched.new(name: "the index on #{table}.#{column}", words: Names.words(table) | Names.words(column), only: ['foreign key'])
      end

      def with_what_is_built_on(touched)
        seen = touched.to_set(&:words)
        queue = touched.dup
        queue.each do |item|
          next if item.only || item.words.empty?

          built_on(item).each { |dependent| queue << dependent if seen.add?(dependent.words) }
        end
      end

      def built_on(item)
        mentioning(item.words).flat_map do |entry|
          elements = @changes.elements(entry) or next named(entry)
          next [] if Names.words(entry.object.name) <= item.words

          elements.select { |element| element.name && item.words <= Names.words(element.text) }.flat_map { |element| part_of(entry, element.name) }
        end
      end

      # Statements that others can be built on and that hold all the words
      def mentioning(words)
        words.map { |word| builders.fetch(word, []) }.min_by(&:size).filter_map { |entry, entry_words| entry if words <= entry_words }
      end

      def builders
        @builders ||= [*@changes.side.values, *@changes.removed, *@changes.changed.map(&:first)].each_with_object({}) do |entry, builders|
          next unless entry.object.object_type == 'table' || BUILDERS.include?(entry.object.object_type)

          pair = [entry, Names.words(entry.text)]
          pair.last.each { |word| (builders[word] ||= []) << pair }
        end
      end
    end
  end
end
