# frozen_string_literal: true

require_relative 'table'
require_relative 'three_way'

module BetterStructureSql
  class SchemaMerge
    # Merges three versions of a CREATE TABLE column by column
    class TableMerge
      # A table has one of each. SQLite and MySQL accept the key next to the column, too
      ONCE = [/\bAUTO_INCREMENT\b/i, /\bPRIMARY\s+KEY\b/i].freeze
      # The name of an identity column's sequence, or something quoted that only looks like it
      SEQUENCE = /#{SchemaDiff::ObjectKey::SINGLE_QUOTED}|\bSEQUENCE NAME (#{SchemaDiff::ObjectKey::NAME})|#{SchemaDiff::ObjectKey::QUOTED_IDENTIFIER}/
      # What a constraint of PostgreSQL makes unique: the list of columns of a key, or all of an EXCLUDE
      UNIQUE_KEY = /\A(?:CONSTRAINT #{SchemaDiff::ObjectKey::IDENTIFIER} )?(?:(?:PRIMARY KEY|UNIQUE)[^(]*(?<columns>\((?:[^()"]|#{SchemaDiff::ObjectKey::QUOTED_IDENTIFIER})*\))|(?<exclusion>EXCLUDE .*))/m

      # @param base [String] The statement both sides started from
      # @param ours [String]
      # @param theirs [String]
      # @param dialect [Symbol] :postgresql, :mysql or :sqlite
      def initialize(base, ours, theirs, dialect)
        @dialect = dialect
        @tables = [base, ours, theirs].map { |sql| Table.parse(sql, dialect) }
        @lists = ThreeWay.new(*@tables.map(&:elements)) if @tables.all?
      end

      # A new column goes to the end, and only one side can have done that first
      #
      # @return [Array<Symbol>] The sides, :ours and :theirs, that have to be the first one for the columns to be in the
      #   order of a real table. None when either will do, both when there is no such order
      def first_sides
        return [] unless @lists

        { ours: sides.first, theirs: sides.first.reverse }.filter_map do |name, (side, other)|
          name if added_before_common?(side, other) || added_after_lost?(side, other) || (added_again?(side, other) && own_columns(other, side).any?)
        end
      end

      # @param first [Symbol] The side whose new columns come first, the same for all tables of a dump
      # @return [String, nil] What both sides did to the table; nil when they cannot both have done it, or it is not clear
      def merged(first)
        return unless @lists && (first_sides - [first]).empty?

        @lists = ThreeWay.new(*@tables.values_at(0, 2, 1).map(&:elements)) if first == :theirs
        head, tail = %i[head tail].map { |part| keep_changed(*@tables.map(&part)) }
        elements = merge_elements
        "#{head}(#{elements.map(&:source).join(',')}#{tail}" if head && tail && elements
      end

      private

      # The value of a three-way merge when at most one side changed it
      def keep_changed(base, ours, theirs)
        return ours if ours == theirs || theirs == base

        theirs if ours == base
      end

      def merge_elements
        order = @lists.order
        return if order.nil? || unclear_place? || two_renamed_to_one? || sides.any? { |side, other| new_name_for_old?(side, other) || moved_and_added?(side, other) }

        elements = order.filter_map { |key| merge_element(*@lists.versions(key)) }
        return if elements.include?(:conflict) || !columns.map(&:key).intersect?(elements.map(&:key))

        return if elements.flat_map { |element| element.text.scan(SEQUENCE).flatten.compact }.uniq! || equal_keys?(elements)

        texts = elements.map { |element| @tables.first.unquoted(element.text) }
        elements if ONCE.none? { |pattern| texts.many? { |text| text.match?(pattern) } }
      end

      # PostgreSQL makes one constraint of equal keys in one CREATE TABLE. A dump therefore adds the second one behind the table
      def equal_keys?(elements)
        return false unless @dialect == :postgresql

        keys = elements.reject(&:column?).filter_map { |element| element.text.match(UNIQUE_KEY) }.map do |key|
          key[:exclusion] || key[:columns].scan(SchemaDiff::ObjectKey::IDENTIFIER).map { |name| SchemaDiff::ObjectKey.unquoted(name) }
        end
        keys.uniq.size < keys.size
      end

      # SQLite keeps the text of a table as it was written, and adds a column after the line break at its end.
      # That belongs to the last column then, and nobody can tell where it goes when the other side changed that one
      def merge_element(base, ours, theirs)
        return ours&.source == base&.source ? theirs : ours if ours&.text == theirs&.text

        changed, other = ours&.text == base&.text ? [theirs, ours] : [ours, theirs]
        other&.source == base&.source ? changed : :conflict
      end

      def sides = [@lists.ours, @lists.theirs].permutation(2)

      def columns = @lists.base.values.select(&:column?)

      # New columns only this side has
      def own_columns(side, other)
        side.values.select { |element| element.column? && !@lists.base.key?(element.key) && !other.key?(element.key) }
      end

      # Whether the side has a column of its own before a new one that both have
      def added_before_common?(side, other)
        new = side.values.select { |element| element.column? && !@lists.base.key?(element.key) }
        new.drop_while { |element| other.key?(element.key) }.any? { |element| other.key?(element.key) }
      end

      # Whether the side put a column behind one that the other side dropped. Only MySQL can, at any place but the end
      def added_after_lost?(side, other)
        @lists.news(side).any? { |place, elements| elements.first.column? && place != columns.last.key && @lists.base.key?(place) && !other.key?(place) }
      end

      # Whether what stands at the end may be the last column of the base, removed and added again
      def added_again?(side, other)
        ends_otherwise?(side) && (side.key?(columns.last.key) || own_columns(side, other).any?)
      end

      # Whether the last column of the base is gone, changed, or has a new one before it
      def ends_otherwise?(side)
        last = columns.last
        place = columns[..-2].map(&:key).reverse.find { |key| side.key?(key) }
        side[last.key]&.text != last.text || (@lists.news(side).key?(place) && !@lists.losses(side).key?(place))
      end

      # New columns of both sides in one place, and not at the end: only MySQL can put them there
      def unclear_place?
        places = sides.first.map { |side| @lists.news(side).select { |_place, elements| elements.first.column? }.keys }
        places.reduce(:&).any? { |place| place != columns.last.key && (place.nil? || @lists.base.key?(place)) }
      end

      # A new column of both sides may be another old one on each
      def two_renamed_to_one?
        gone = sides.first.map { |side| columns.map(&:key) - side.keys }
        gone.permutation(2).all? { |one, other| (one - other).any? } && sides.first.map(&:keys).reduce(:&).any? { |key| key.first == :column && !@lists.base.key?(key) }
      end

      # A new column where an old one was may be the old one under another name, and so may any new constraint, or one
      # that is not what it was. Then the other side cannot have removed the old one as well, nor added one with the new name
      def new_name_for_old?(side, other)
        gone = by_place(@lists.losses(side))
        new = by_place(@lists.news(side).transform_values { |elements| elements.map(&:key) })
        return true if (gone.keys & new.keys).any? { |place| !gone[place].all? { |key| other.key?(key) } || new[place].any? { |key| other.key?(key) } }

        gone.values.flatten(1).any? { |key| !other.key?(key) } && side.any? { |key, element| @lists.base.key?(key) && @lists.base[key].text != element.text }
      end

      # Constraints are listed by name, their place tells nothing
      def by_place(keys)
        keys.flat_map { |place, list| list.map { |key| [key.first == :column ? place : :constraints, key] } }.group_by(&:first).transform_values { |pairs| pairs.map(&:last) }
      end

      # Nobody can tell where a new column goes among columns that moved
      def moved_and_added?(side, other)
        return @lists.news(other).any? if @lists.reordered?(side)

        columns, others = [side, other].map { |list| list.values.select(&:column?).map(&:key) }
        !@lists.reordered?(other) && (columns & others) != (others & columns)
      end
    end
  end
end
