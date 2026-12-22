# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Sqlite
      # Scanning of CREATE statements, aware of quotes and nested parentheses
      module SqlScanner
        # Characters opening a quoted string or identifier in SQLite SQL
        QUOTE_CHARS = %w[' " `].freeze

        private

        # Top-level comma-separated elements (columns and table constraints) of a CREATE TABLE
        #
        # @param sql [String] CREATE TABLE statement
        # @return [Array<String>] Element definitions
        def table_elements(sql)
          body = balanced_parenthesized(sql, sql.index('('))[1...-1]
          elements = [+'']
          scan_sql(body) do |char, depth|
            next elements << +'' if char == ',' && depth&.zero?

            elements.last << char
          end
          elements.map(&:strip)
        end

        # Unquoted leading identifier of a table element
        #
        # @param element [String] Column or constraint definition
        # @return [String] Identifier
        def element_name(element)
          token = element[/\A(?:"(?:[^"]|"")+"|`[^`]+`|\[[^\]]+\]|[^\s]+)/]
          token.match?(/\A["`\[]/) ? token[1...-1].gsub('""', '"') : token
        end

        # Return the parenthesized expression starting at +open_index+, honoring
        # nesting and quoted strings/identifiers
        #
        # @param sql [String] SQL text
        # @param open_index [Integer] Index of the opening parenthesis
        # @return [String] Text from the opening to the matching closing parenthesis
        # @raise [Error] If the parenthesis is never closed
        def balanced_parenthesized(sql, open_index)
          scan_sql(sql[open_index..]).with_index do |(char, depth), offset|
            return sql[open_index, offset + 1] if char == ')' && depth&.zero?
          end
          raise Error, "Unbalanced parentheses in: #{sql}"
        end

        # Yield each character with the parenthesis depth outside quoted text
        # (depth after an opening and before a closing parenthesis are the same
        # level, so a ")" yielded with depth 0 closes the outermost group)
        #
        # @param sql [String] SQL text
        # @yieldparam char [String] Character
        # @yieldparam depth [Integer, nil] Parenthesis depth, nil inside quotes
        # @return [Enumerator] When no block is given
        def scan_sql(sql)
          return enum_for(:scan_sql, sql) unless block_given?

          depth = 0
          quote = nil
          sql.each_char do |char|
            if quote
              quote = nil if char == quote
              yield char, nil
            elsif QUOTE_CHARS.include?(char)
              quote = char
              yield char, nil
            else
              depth -= 1 if char == ')'
              yield char, depth
              depth += 1 if char == '('
            end
          end
        end
      end
    end
  end
end
