# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Sqlite
      # Views
      module Views
        # CREATE VIEW statement; captures the SELECT after an optionally quoted view name
        VIEW_STATEMENT = /\ACREATE\s+(?:TEMP(?:ORARY)?\s+)?VIEW\s+(?:IF\s+NOT\s+EXISTS\s+)?
                          (?:"(?:[^"]|"")+"|`[^`]+`|\[[^\]]+\]|[^\s(]+)\s+AS\s+(.*)\z/imx

        # Fetch all views from the database
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of view hashes with :schema, :name, :definition, :sql, :updatable
        #   (:definition is the SELECT statement; :sql the original CREATE VIEW statement)
        def fetch_views(connection)
          query = <<~SQL.squish
            SELECT name, sql
            FROM sqlite_master
            WHERE type = 'view'
            ORDER BY name
          SQL

          connection.execute(query).map do |row|
            {
              schema: 'main',
              name: row['name'],
              definition: view_select(row['sql']),
              sql: row['sql'],
              updatable: false # SQLite views are read-only unless INSTEAD OF triggers exist
            }
          end
        end

        private

        # Extract the SELECT statement from a CREATE VIEW statement
        #
        # @param sql [String] CREATE VIEW statement from sqlite_master
        # @return [String] View query
        # @raise [Error] If the statement cannot be parsed
        def view_select(sql)
          select = sql[VIEW_STATEMENT, 1]
          raise Error, "Unable to parse view definition: #{sql}" unless select

          select
        end
      end
    end
  end
end
