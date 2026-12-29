# frozen_string_literal: true

module BetterStructureSql
  class SchemaDiff
    # The line breaks git writes on Windows (core.autocrlf). They are in every line then, those of strings and
    # functions too, and nobody can tell which ones are a part of the schema
    module LineBreaks
      # @param text [String]
      # @return [Boolean] Whether every line ends as on Windows
      def self.windows?(text)
        text.include?("\r\n") && !text.match?(/(?<!\r)\n/)
      end

      # @param text [String]
      # @return [String]
      def self.unix(text) = text.gsub("\r\n", "\n")
    end
  end
end
