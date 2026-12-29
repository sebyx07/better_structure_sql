# frozen_string_literal: true

module BetterStructureSql
  class SchemaDiff
    # A dump with its statements, read once for comparisons with several others
    class ParsedDump
      # @return [String]
      attr_reader :sql

      # @param sql [String]
      # @param dialect [Symbol] :postgresql, :mysql or :sqlite
      def initialize(sql, dialect)
        @sql = sql
        @dialect = dialect
        @statements = {}
      end

      # @param unix [Boolean] Whether to read it with the line breaks of Unix
      # @return [Array<String>] See {SchemaDiff.statements}
      def statements(unix: false)
        @statements[unix] ||= SchemaDiff.statements(unix ? LineBreaks.unix(sql) : sql, @dialect)
      end

      # @return [Boolean]
      def windows? = LineBreaks.windows?(sql)
    end
  end
end
