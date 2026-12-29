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
          rows = connection.select_rows(<<~SQL.squish)
            SELECT ROUTINE_NAME, ROUTINE_TYPE, ROUTINE_COMMENT, COLLATION_CONNECTION, SQL_MODE
            FROM information_schema.ROUTINES
            WHERE ROUTINE_SCHEMA = DATABASE()
              AND ROUTINE_TYPE IN ('PROCEDURE', 'FUNCTION', 'PACKAGE', 'PACKAGE BODY')
          SQL

          # The type puts a PACKAGE before its PACKAGE BODY
          rows.sort_by { |name, type| [name, type] }.map do |name, type, comment, collation, sql_mode|
            # The table MariaDB keeps routines in has another name for this one
            sql_mode = sql_mode.sub(/(?<!ALLOW_)INVALID_DATES/, 'ALLOW_INVALID_DATES')
            statement = stored_statement(connection, "SHOW CREATE #{type} #{quote_identifier(name)}", 2, sql_mode)
            statement = with_catalog_text(statement, name, comment, sql_mode)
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
