# frozen_string_literal: true

require 'strscan'
require_relative '../schema_diff/object_key'
require_relative '../schema_diff/definition'

module BetterStructureSql
  class SchemaMerge
    # A CREATE TABLE statement as a list of columns and constraints
    class Table
      # A column or constraint. source: its text with the white space around it
      Element = Data.define(:key, :name, :text, :source, :position) do
        # @return [Boolean] For {ThreeWay}: none belongs to the one before it
        def part? = false

        # @return [Boolean]
        def column? = key.first == :column
      end

      IDENTIFIER = SchemaDiff::ObjectKey::IDENTIFIER
      # Not a partition or a table of a type, whose columns are listed somewhere else
      HEAD = /\ACREATE\s+(?:TEMP\w*\s+|UNLOGGED\s+)?TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?#{SchemaDiff::ObjectKey::NAME}\s*\z/i
      CONSTRAINT_NAME = /\A(?:CONSTRAINT|(?:\w+\s+)?(?:KEY|INDEX))\s+(#{IDENTIFIER})/i
      PRIMARY_KEY = /\A(?:CONSTRAINT\s+#{IDENTIFIER}\s+)?PRIMARY\s+KEY\b/i

      # @param sql [String] A statement
      # @param dialect [Symbol] :postgresql, :mysql or :sqlite
      # @return [Table, nil] nil when it is not a plain CREATE TABLE, has no columns of its own, holds a comment or the same name twice
      def self.parse(sql, dialect)
        table = new(sql, dialect)
        table if table.elements
      end

      # @return [String] What stands before the list
      attr_reader :head

      # @return [String] What stands after the list
      attr_reader :tail

      # @return [Array<Element>, nil]
      attr_reader :elements

      # @param sql [String]
      # @param dialect [Symbol]
      def initialize(sql, dialect)
        @dialect = dialect
        @patterns = SchemaDiff::Definition::PATTERNS.fetch(dialect)
        scanner = StringScanner.new(sql)
        @head = scanner.scan(@patterns.head)
        @elements = read(scanner) if @head.match?(HEAD) && scanner.skip(/\(/) && !comment?(sql)
      end

      # @param other [Table]
      # @return [Array<Element>, nil] What the other version has not, or has in another shape; nil when they differ in more than elements
      def beyond(other)
        return unless head == other.head && tail.lstrip == other.tail.lstrip

        texts = other.elements.to_h { |element| [element.key, element.text] }
        elements.reject { |element| texts[element.key] == element.text }
      end

      # @param sql [String]
      # @return [String] The text without strings and quoted names
      def unquoted(sql)
        sql.gsub(/#{@patterns.string}|#{SchemaDiff::ObjectKey::QUOTED_IDENTIFIER}/, '')
      end

      private

      def comment?(sql)
        unquoted(sql).match?(%r{--|/\*})
      end

      def read(scanner)
        sources = []
        loop do
          sources << scanner.scan(@patterns.element).to_s
          break unless scanner.skip(/,/)
        end
        return unless scanner.check(/\)/)

        @tail = "#{sources.last[/\s*\z/]}#{scanner.rest}"
        elements = [*sources[..-2], sources.last.rstrip].map { |source| element(source) }
        elements if elements.any?(&:column?) && elements.none? { |element| element.text.empty? } && elements.uniq(&:key).size == elements.size
      end

      def element(source)
        text = source.strip
        column = text[SchemaDiff::Definition::COLUMN_NAMES.fetch(@dialect)]
        name = identity(column || text[CONSTRAINT_NAME, 1])
        return Element.new(key: [:column, name], name:, text:, source:, position: [0]) if column

        primary = text.match?(PRIMARY_KEY)
        Element.new(key: [:constraint, primary ? :primary_key : name || text], name:, text:, source:, position: [1, primary ? 0 : 1, name.to_s])
      end

      # The name as the database compares it
      def identity(name)
        bare = name && SchemaDiff::ObjectKey.unquoted(name)
        @dialect == :postgresql ? bare : bare&.downcase
      end
    end
  end
end
