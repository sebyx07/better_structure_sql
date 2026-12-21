# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # CHECK constraints
      module Constraints
        private

        # Batch fetch all CHECK constraints of the current database
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Hash<String, Array<Hash>>] Hash of table_name => constraint hashes whose
        #   :definition is a complete "CHECK (...)" clause
        def fetch_all_constraints(connection)
          result = Hash.new { |hash, key| hash[key] = [] }
          return result unless supports_check_constraints?

          connection.select_rows(check_constraints_query).each do |table, name, clause, enforced|
            definition = "CHECK (#{unescape_expression(clause)})"
            definition += ' NOT ENFORCED' if enforced == 'NO'
            result[table] << { name:, definition:, type: :check }
          end
          result
        end

        # MySQL keys CHECK constraints by schema (TABLE_NAME lives in TABLE_CONSTRAINTS);
        # MariaDB keys them by table and has no ENFORCED column.
        #
        # @return [String] SQL query returning table, name, clause, enforced
        def check_constraints_query
          if mariadb?
            <<~SQL.squish
              SELECT TABLE_NAME, CONSTRAINT_NAME, CHECK_CLAUSE, 'YES'
              FROM information_schema.CHECK_CONSTRAINTS
              WHERE CONSTRAINT_SCHEMA = DATABASE()
              ORDER BY TABLE_NAME, CONSTRAINT_NAME
            SQL
          else
            <<~SQL.squish
              SELECT tc.TABLE_NAME, cc.CONSTRAINT_NAME, cc.CHECK_CLAUSE, tc.ENFORCED
              FROM information_schema.TABLE_CONSTRAINTS tc
              JOIN information_schema.CHECK_CONSTRAINTS cc
                ON cc.CONSTRAINT_SCHEMA = tc.CONSTRAINT_SCHEMA
                AND cc.CONSTRAINT_NAME = tc.CONSTRAINT_NAME
              WHERE tc.TABLE_SCHEMA = DATABASE()
                AND tc.CONSTRAINT_TYPE = 'CHECK'
              ORDER BY tc.TABLE_NAME, cc.CONSTRAINT_NAME
            SQL
          end
        end
      end
    end
  end
end
