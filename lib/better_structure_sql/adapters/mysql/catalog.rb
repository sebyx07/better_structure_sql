# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # SHOW CREATE access and SQL quoting shared by the queries
      module Catalog
        # A name as SHOW CREATE quotes it: with double quotes when the object was created under ANSI_QUOTES
        QUOTED_NAME = /(?:`(?:[^`]|``)*`|"(?:[^"]|"")*")/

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

        # Order of names in a dump: that of the catalogs, which ignore case and compare "_"
        # to lower-case letters on MySQL and to upper-case ones on MariaDB
        #
        # @param name [String] Index or constraint name
        # @return [Array<String>] Sort key
        def name_order(name)
          [mariadb? ? name.upcase : name.downcase, name]
        end

        # Run a SHOW CREATE statement and return its CREATE statement column
        #
        # @param column [Integer] Result column holding the statement (views: 1;
        #   routines and triggers, which report sql_mode first: 2)
        # @return [String] CREATE statement in UTF-8
        # @raise [IntrospectionError] If the statement is hidden (missing privileges)
        def show_create(connection, statement, column)
          create_statement = connection.select_rows(statement).first&.at(column)
          raise IntrospectionError, "#{statement} returned no definition; check the user's privileges" if create_statement.nil?

          # A result without a character set (see {Tables#fetch_tables}) comes as a binary string
          (+create_statement).force_encoding(Encoding::UTF_8)
        end

        # @return [String] Single-quoted MySQL string literal
        def quote_string(value)
          "'#{value.gsub(/[\\']/) { |char| char * 2 }}'"
        end
      end
    end
  end
end
