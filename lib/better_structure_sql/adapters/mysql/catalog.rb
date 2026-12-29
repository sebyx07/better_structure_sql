# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # SHOW CREATE access and SQL quoting shared by the queries
      #
      # Names in a dump are in the order of their bytes, which Ruby sorts them in. An ORDER BY depends on the server, on
      # its version and on lower_case_table_names: case may count or not, and "_" comes before the letters or after them.
      module Catalog
        # A name as SHOW CREATE quotes it: with double quotes when the object was created under ANSI_QUOTES
        QUOTED_NAME = /(?:`(?:[^`]|``)*`|"(?:[^"]|"")*")/

        # Atomic: a comment never ends later than at its first end
        SQL_COMMENT = %r{(?>/\*.*?\*/|(?:\#|--(?=\s))[^\n]*)}m

        # How the servers print the characters a string has to escape
        ESCAPE = /''|\\[0nrZ'\\]/n
        ESCAPED = { "''" => "'", '\0' => "\0", '\n' => "\n", '\r' => "\r", '\Z' => "\x1A", "\\'" => "'", '\\\\' => '\\' }.freeze
        private_constant :ESCAPE, :ESCAPED

        # Statement that runs with its own session settings and leaves the session as it was
        #
        # @param statement [String] SQL ending in ";"
        # @param settings [Hash<Symbol, String>] Session variable => value
        # @return [String] The statement between two SET statements, or alone without settings
        def in_session(statement, settings)
          return statement if settings.empty?

          saved = settings.keys.map { |name| "@saved_#{name} = @@#{name}" }
          changed = settings.map { |name, value| "#{name} = #{quote_string(value)}" }
          restored = settings.keys.map { |name| "#{name} = @saved_#{name}" }
          "SET #{(saved + changed).join(', ')};\n#{statement}\nSET #{restored.join(', ')};"
        end

        # @param sql [String] SQL text
        # @return [String] The text without the COMMENT clauses of tables, columns, indexes and partitions
        def without_comments(sql)
          sql.gsub(TableDefinition::COMMENT, '\k<kept>')
        end

        private

        # Run a SHOW CREATE statement and return its CREATE statement column
        #
        # @param column [Integer] Result column holding the statement (views: 1;
        #   routines and triggers, which report sql_mode first: 2)
        # @return [String] CREATE statement in valid UTF-8
        # @raise [IntrospectionError] If the statement is hidden (missing privileges)
        def show_create(connection, statement, column)
          create_statement = connection.select_rows(driver_text(statement)).first&.at(column)
          raise IntrospectionError, "#{statement} returned no definition; check the user's privileges" if create_statement.nil?

          # A result without a character set (see {Tables#fetch_tables}) comes as a binary string
          printable((+create_statement).force_encoding(Encoding::UTF_8))
        end

        # The servers print a binary string as raw bytes. Those that are not text become x'...', which means the same
        def printable(sql)
          return sql if sql.valid_encoding?

          token = /(?<introducer>(?<!\w)_\w+)?(?<text>#{TableDefinition::STRING}|#{TableDefinition::IDENTIFIER})/o
          sql.b.gsub(token) do |match|
            next match if match.dup.force_encoding(sql.encoding).valid_encoding?

            introducer, text = Regexp.last_match.values_at(:introducer, :text)
            "#{"#{introducer} " if introducer}x'#{text[1..-2].gsub(ESCAPE, ESCAPED).unpack1('H*')}'"
          end.force_encoding(sql.encoding)
        end

        # @param printed [String] Quoted name from SHOW CREATE
        # @param name [String] Name from the catalog
        # @return [String] The name in the same kind of quotes
        def requote(printed, name)
          quote = printed[0]
          "#{quote}#{name.gsub(quote, quote * 2)}#{quote}"
        end

        # @return [String] Single-quoted MySQL string literal
        def quote_string(value)
          "'#{value.gsub(/[\\']/) { |char| char * 2 }}'"
        end
      end
    end
  end
end
