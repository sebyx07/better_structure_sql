# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Sqlite
      # Reads CREATE statements token by token, so nothing inside a comment, a string or a
      # quoted identifier is mistaken for syntax
      module SqlScanner
        TOKEN = %r{
          --[^\n]* | /\*.*?(?:\*/|\z) |                                    # comments
          '(?:[^']|'')*' | "(?:[^"]|"")*" | `(?:[^`]|``)*` | \[[^\]]*\] |  # strings, quoted identifiers
          \s+ | [\w$[^[:ascii:]]]+ | .                                     # blanks, words, symbols
        }mx

        BLANK_TOKEN = %r{\A(?:\s|--|/\*)}

        # How a token changes the parenthesis depth
        NESTING = { '(' => 1, ')' => -1 }.freeze

        private

        # @param sql [String] SQL text
        # @return [Array<String>] Tokens, blanks and comments included: joined, they are the SQL text
        def sql_tokens(sql)
          sql.scan(TOKEN)
        end

        # @param tokens [Array<String>] Tokens
        # @return [Array<Integer>] Positions of the tokens that are neither blank nor comment
        def code_positions(tokens)
          tokens.each_index.reject { |position| tokens[position].match?(BLANK_TOKEN) }
        end

        # The parenthesized group starting at +open+
        #
        # @param tokens [Array<String>] Tokens
        # @param open [Integer] Position of the opening parenthesis
        # @return [Array<String>] Tokens from the opening to the matching closing parenthesis
        # @raise [IntrospectionError] If the parenthesis is never closed
        def parenthesized(tokens, open)
          depth = 0
          (open...tokens.length).each do |position|
            depth += NESTING.fetch(tokens[position], 0)
            return tokens[open..position] if depth.zero?
          end
          raise IntrospectionError, "Unbalanced parentheses in: #{tokens.join}"
        end

        # Columns and table constraints of a CREATE TABLE statement
        #
        # @param sql [String] CREATE TABLE statement
        # @return [Array<Array<String>>] Tokens of each element, starting at its first word
        def table_elements(sql)
          tokens = sql_tokens(sql)
          depth = 0
          elements = parenthesized(tokens, tokens.index('('))[1...-1].each_with_object([[]]) do |token, found|
            depth += NESTING.fetch(token, 0)
            token == ',' && depth.zero? ? found << [] : found.last << token
          end
          elements.map { |element| element.drop_while { |token| token.match?(BLANK_TOKEN) } }
        end

        # @param token [String] Identifier, quoted in any of the ways SQLite accepts
        # @return [String] Its name
        def identifier_name(token)
          return token unless token.start_with?('"', '`', '[', "'")

          token[1...-1].gsub(token[-1] * 2, token[-1])
        end

        # Statement text that can be followed by a ";"
        #
        # SQLite stores what follows some statements as part of them, up to the ";": a line
        # comment there would swallow the ";" the dump adds.
        #
        # @param sql [String] Statement from sqlite_master
        # @return [String] The statement, with a line break after a final line comment
        def terminable(sql)
          return sql unless sql.include?('--')

          sql_tokens(sql).last.start_with?('--') ? "#{sql}\n" : sql
        end
      end
    end
  end
end
