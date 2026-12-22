# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Stored procedures and functions, and MariaDB's packages
      module Routines
        # Fetch all routines from the current database
        #
        # The statements come from SHOW CREATE, one query per routine: information_schema has no
        # parameter list as it was written, and its copy of a body is not the original (literals
        # with a character set introducer are transcoded, 4-byte characters become "?").
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of routine hashes with :schema, :name, :definition (complete statements)
        def fetch_functions(connection)
          # Sorting by type puts a PACKAGE before its PACKAGE BODY
          rows = connection.select_rows(<<~SQL.squish)
            SELECT ROUTINE_NAME, ROUTINE_TYPE, COLLATION_CONNECTION, SQL_MODE
            FROM information_schema.ROUTINES
            WHERE ROUTINE_SCHEMA = DATABASE()
              AND ROUTINE_TYPE IN ('PROCEDURE', 'FUNCTION', 'PACKAGE', 'PACKAGE BODY')
            ORDER BY ROUTINE_NAME, ROUTINE_TYPE
          SQL

          rows.map do |name, type, collation, sql_mode|
            statement = show_create(connection, "SHOW CREATE #{type} #{quote_identifier(name)}", 2)
            settings = stored_settings(connection, collation, sql_mode)
            # A package holds ";" outside any block: the SETs around it tell the loader where it ends
            settings[:sql_mode] = sql_mode if type.start_with?('PACKAGE')
            { schema: 'public', name:, definition: loadable_statement(statement, settings) }
          end
        end
      end
    end
  end
end
