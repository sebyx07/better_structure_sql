# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Stored procedures and functions
      module Routines
        # Fetch all stored procedures and functions from the current database
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of routine hashes with :schema, :name, :definition
        def fetch_functions(connection)
          rows = connection.select_rows(<<~SQL.squish)
            SELECT ROUTINE_NAME, ROUTINE_TYPE
            FROM information_schema.ROUTINES
            WHERE ROUTINE_SCHEMA = DATABASE()
              AND ROUTINE_TYPE IN ('PROCEDURE', 'FUNCTION')
            ORDER BY ROUTINE_NAME
          SQL

          rows.map do |name, type|
            {
              schema: 'public',
              name:,
              definition: show_create(connection, "SHOW CREATE #{type} #{quote_identifier(name)}", 2)
            }
          end
        end
      end
    end
  end
end
