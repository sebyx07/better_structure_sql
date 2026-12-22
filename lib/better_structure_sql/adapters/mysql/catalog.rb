# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # SHOW CREATE access and SQL quoting shared by the queries
      module Catalog
        private

        # Run a SHOW CREATE statement and return its CREATE statement column
        #
        # @param column [Integer] Result column holding the statement (views: 1;
        #   routines and triggers, which report sql_mode first: 2)
        # @return [String] CREATE statement
        # @raise [Error] If the statement is hidden (missing privileges)
        def show_create(connection, statement, column)
          create_statement = connection.select_rows(statement).first&.at(column)
          raise Error, "#{statement} returned no definition; check the user's privileges" if create_statement.nil?

          create_statement
        end

        # MySQL's information_schema escapes quotes and backslashes inside
        # expressions (CHECK_CLAUSE, expression defaults)
        # as if they were string literals; undo it to get the SQL SHOW CREATE
        # TABLE shows. MariaDB stores the SQL unescaped.
        #
        # @return [String] SQL expression
        def unescape_expression(expression)
          return expression if mariadb?

          expression.gsub(/\\([\\'])/, '\1')
        end

        # @return [String] Single-quoted MySQL string literal
        def quote_string(value)
          "'#{value.gsub(/[\\']/) { |char| char * 2 }}'"
        end
      end
    end
  end
end
