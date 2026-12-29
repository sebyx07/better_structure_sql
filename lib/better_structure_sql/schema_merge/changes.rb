# frozen_string_literal: true

require_relative 'names'
require_relative 'table'

module BetterStructureSql
  class SchemaMerge
    # What one side did to the statements of the base
    class Changes
      # A statement that is new, or has something new. words: those of the new text
      Written = Data.define(:entry, :words)

      # Neither uses a name of the schema
      UNRELATED = %w[migration setting pragma].freeze

      # @return [Array<Dump::Entry>] New statements
      attr_reader :added

      # @return [Array<Dump::Entry>] Statements of the base that are gone
      attr_reader :removed

      # @return [Array<Array(Dump::Entry, Dump::Entry)>] Statement of the base, and as it is now
      attr_reader :changed

      # @return [Hash<Array, Dump::Entry>] All statements of this side by key
      attr_reader :side

      # @param base [Hash<Array, Dump::Entry>] Statements by key
      # @param side [Hash<Array, Dump::Entry>]
      # @param dialect [Symbol] :postgresql, :mysql or :sqlite
      def initialize(base, side, dialect)
        @base = base
        @side = side
        @dialect = dialect
        @tables = {}.compare_by_identity
        @added = side.reject { |key, _| base.key?(key) }.values
        @removed = base.reject { |key, _| side.key?(key) }.values
        @changed = (base.keys & side.keys).filter_map { |key| [base[key], side[key]] if base[key].text != side[key].text }
      end

      # @return [Array<Written>]
      def written
        @written ||= [*added.map { |entry| [entry, entry.text] }, *changed.map { |old, new| [new, new_text(old, new)] }].filter_map do |entry, text|
          next if UNRELATED.include?(entry.object.object_type)

          # What a comment says is no name
          Written.new(entry:, words: Names.words(entry.object.object_type == 'comment' ? entry.object.name : text))
        end
      end

      # @return [Array<Dump::Entry>] Statements that lost something of what they were in the base
      def reshaped
        changed.reject { |old, new| beyond(old, new) == [] }.map(&:last)
      end

      # Whether a changed table may be a new one under the name of the old: a new table is what that one was
      #
      # @param old [Dump::Entry] CREATE TABLE statement of the base
      # @return [Boolean]
      def taken_over?(old)
        @added_tables ||= added.filter_map { |entry| elements(entry)&.map(&:text) }.to_set
        @added_tables.include?(elements(old)&.map(&:text))
      end

      # @param entry [Dump::Entry]
      # @return [Boolean] Whether the base has no such statement
      def new?(entry) = !@base.key?(entry.key)

      # @param entry [Dump::Entry] CREATE TABLE statement of this side
      # @return [Array<Table::Element>] Columns and constraints that are new, or have another shape
      def new_elements(entry)
        old = @base[entry.key]
        (old ? beyond(entry, old) : elements(entry)) || []
      end

      # @param entry [Dump::Entry] CREATE TABLE statement of this side
      # @return [Array<Table::Element>] Columns that have another shape than in the base, as they were and as they are
      def changed_columns(entry)
        old = @base[entry.key]
        return [] unless old && elements(old) && elements(entry)

        kept = elements(old).map(&:key) & elements(entry).map(&:key)
        [*beyond(old, entry), *beyond(entry, old)].select { |element| element.column? && kept.include?(element.key) }
      end

      # @param entry [Dump::Entry]
      # @return [Array<Table::Element>, nil] Its columns and constraints, nil when it is not a table that has a list of them
      def elements(entry) = table(entry)&.elements

      # @param entry [Dump::Entry] CREATE TABLE statement
      # @param elements [Array<Table::Element>] Some of its elements
      # @return [Array<String>] Names of the sequences PostgreSQL creates with these columns
      def sequences(entry, elements)
        elements.select(&:column?).filter_map { |column| table(entry).sequence_of(column) }
      end

      # @param entry [Dump::Entry]
      # @param other [Dump::Entry]
      # @return [Array<Table::Element>, nil] What the other one has not, or has in another shape; nil when they differ in more than that
      def beyond(entry, other)
        one = table(entry)
        another = table(other)
        one.beyond(another) if one && another
      end

      # @param old [Dump::Entry] CREATE TABLE statement of the base
      # @param new [Dump::Entry] The same of this side
      # @return [Array<Table::Element>, nil] What is gone or has another meaning, see {#beyond}
      def lost(old, new)
        beyond(old, new)&.reject { |element| table(old).respelled?(table(new), element) }
      end

      private

      def table(entry)
        @tables[entry] ||= Table.parse(entry.text, @dialect) if entry.object.object_type == 'table'
      end

      def new_text(old, new)
        elements = beyond(new, old)
        elements ? [new.object.name, *elements.map(&:text)].join(' ') : new.text
      end
    end
  end
end
