# frozen_string_literal: true

require 'strscan'

module BetterStructureSql
  class SchemaDiff
    # The parenthesised list of a CREATE TABLE or CREATE TYPE statement, element by element
    class Definition
      # name: as written; text: the rest of the definition, e.g. "varchar(50) NOT NULL"
      Column = Data.define(:name, :text)

      # MySQL writes a quote in a string as \' too
      MYSQL_STRING = /'(?:[^'\\]++|\\.|'')*+'/m

      # How to step over a piece of SQL: commas and parentheses in strings, quoted identifiers and comments are text
      Patterns = Data.define(:string, :text, :group, :head, :element)
      PATTERNS = %i[postgresql mysql sqlite].to_h do |dialect|
        string = dialect == :mysql ? MYSQL_STRING : ObjectKey::SINGLE_QUOTED
        text = %r{#{string}|#{ObjectKey::QUOTED_IDENTIFIER}|#{ObjectKey::SQL_COMMENT}|[/-]}
        group = %r{(?<group>\((?:[^()'"`/-]++|#{text}|\g<group>)*+\))}
        [dialect, Patterns.new(string:, text:, group:, head: %r{(?:[^('"`/-]++|#{text})*+}, element: %r{(?:[^(),'"`/-]++|#{text}|#{group})++})]
      end.freeze

      # What opens an item that is not a column. A word the database does not reserve may be the name of one
      TABLE_ITEMS = {
        postgresql: /(?:CONSTRAINT|PRIMARY|UNIQUE|CHECK|FOREIGN|LIKE|EXCLUDE\s*(?:USING|\())\b/i,
        mysql: /(?:CONSTRAINT|PRIMARY|UNIQUE|CHECK|FOREIGN|LIKE|KEY|INDEX|FULLTEXT|SPATIAL|PERIOD\s+FOR)\b/i,
        sqlite: /(?:CONSTRAINT|PRIMARY|UNIQUE|CHECK|FOREIGN)\b/i
      }.freeze
      COLUMN_NAMES = TABLE_ITEMS.transform_values do |table_item|
        /\A(?:#{ObjectKey::QUOTED_IDENTIFIER}|(?!#{table_item})#{ObjectKey::IDENTIFIER})/
      end.freeze
      # What stands before a list of columns. A partition or a typed table names another relation in between
      LIST_HEAD = /\sTABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?#{ObjectKey::NAME}\s*\z/i
      # What can follow the type of a column
      COLUMN_OPTION = /
        (?:\s|\A)(?:COLLATE|CHARACTER\s+SET|GENERATED|NOT|NULL|DEFAULT|AUTO_INCREMENT|ON\s+UPDATE|PRIMARY|UNIQUE|CHECK|REFERENCES|CONSTRAINT|COMMENT|AS)\b
      /xi

      # @param sql [String] CREATE TABLE or CREATE TYPE statement
      # @param dialect [Symbol] :postgresql, :mysql or :sqlite
      def initialize(sql, dialect)
        @sql = sql
        @dialect = dialect
        @patterns = PATTERNS.fetch(dialect)

        # Positions of the commas between elements, in bytes
        @commas = []
        scanner = StringScanner.new(sql)
        @head = scanner.scan(@patterns.head)
        @elements = scanner.skip(/\(/) ? scan_elements(scanner) : []
        scanner.skip(/\)/)
        @tail = scanner.rest
      end

      # @return [Array<String>] The columns, constraints or values in the list
      attr_reader :elements

      # @param elements [Array<String>]
      # @return [String] The statement with these in the list, a line for each
      def with(elements)
        "#{@head}(\n#{elements.map { |element| "  #{element}" }.join(",\n")}\n)#{@tail}"
      end

      # @return [Definition] The same with a line per element, when the statement stands on one line
      def in_lines
        return self if @elements.empty? || @sql.include?("\n")

        self.class.new(with(@elements), @dialect)
      end

      # @return [Array<String>] Its lines
      def lines
        @sql.split("\n", -1)
      end

      # @return [Array<String>] What to compare the lines by: without a comma between elements at their end. The
      #   last column gains one when another column follows it
      def line_keys
        sql = @sql.b
        @commas.each { |position| sql.setbyte(position, 0) }
        sql.split("\n", -1).map { |line| line.delete_suffix("\0") }
      end

      # @return [Boolean] Whether every column is in the statement: a partition, a typed table or an inheritance
      #   child has some from another relation
      def lists_columns?
        @head.match?(LIST_HEAD) && !@tail.match?(/\A\s*INHERITS\b/i)
      end

      # @return [Hash<String, Column>] Columns by the name the database knows them by, whatever the quotes
      #   (and the case, where it ignores that); empty when the statement lists none
      def columns
        @columns ||= @elements.each_with_object({}) do |element, columns|
          text = element.gsub(@patterns.text) { |part| part.start_with?('--', '/*') ? '' : part }.strip
          name = text.slice!(COLUMN_NAMES.fetch(@dialect))
          columns[identity(name)] = Column.new(name:, text: text.strip) if name
        end
      end

      # @param column [Column]
      # @return [String] Its type in lower case, e.g. "varchar(50)"; the values of an enum as they are
      def type_of(column)
        # The values of an enum are not options, whatever words they hold
        text = column.text
        options = text.gsub(@patterns.group) { |arguments| '-' * arguments.length }
        type = text[0...(options.index(COLUMN_OPTION) || text.length)]
        type.gsub(/#{@patterns.string}|[^']+/) { |part| part.start_with?("'") ? part : part.gsub(/\s+/, ' ').downcase }.strip
      end

      # @param column [Column]
      # @return [Boolean]
      def not_null?(column)
        serial?(column) || option?(column, /\bNOT\s+NULL\b/i)
      end

      # @param column [Column]
      # @return [Boolean] Whether it has a sequence of its own that no other statement mentions
      def serial?(column)
        @dialect == :postgresql && column.text.match?(/\A(?:big|small)?serial\b/)
      end

      # @param column [Column]
      # @return [Boolean] Whether other columns compute its value
      def generated?(column)
        option?(column, /\bAS\s*\(/i)
      end

      private

      def identity(name)
        bare = ObjectKey.unquoted(name)
        @dialect == :postgresql && bare != name ? bare : bare.downcase
      end

      # Whether the options of a column hold the pattern, outside strings and parentheses
      def option?(column, pattern)
        text = column.text
        text.match?(pattern) && text.gsub(@patterns.string, "''").gsub(@patterns.group, '()').match?(pattern)
      end

      def scan_elements(scanner)
        elements = []
        loop do
          elements << scanner.scan(@patterns.element).to_s.strip
          return elements.reject(&:empty?) unless scanner.skip(/,/)

          @commas << (scanner.pos - 1)
        end
      end
    end
  end
end
