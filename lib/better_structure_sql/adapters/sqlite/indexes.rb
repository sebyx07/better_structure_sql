# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Sqlite
      # Explicitly created indexes
      module Indexes
        # Fetch all explicitly created indexes from the database
        #
        # The definition is the original CREATE INDEX statement, so partial
        # (WHERE) and expression indexes are preserved. Indexes SQLite creates
        # implicitly for PRIMARY KEY/UNIQUE constraints have no SQL and are
        # recreated by their CREATE TABLE.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of index hashes with :table, :name, :columns, :unique, :type, :definition
        def fetch_indexes(connection)
          query = <<~SQL.squish
            SELECT name, tbl_name, sql
            FROM sqlite_master
            WHERE type = 'index'
              AND sql IS NOT NULL
            ORDER BY tbl_name, name
          SQL

          connection.execute(query).map do |row|
            {
              table: row['tbl_name'],
              name: row['name'],
              columns: fetch_index_columns(connection, row['name']),
              unique: row['sql'].match?(/\ACREATE\s+UNIQUE\b/i),
              type: 'BTREE',
              definition: row['sql']
            }
          end
        end

        private

        # Fetch columns for a specific index (expression key parts are omitted)
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param index_name [String] Index name
        # @return [Array<String>] Array of column names
        def fetch_index_columns(connection, index_name)
          connection.execute("PRAGMA index_info(#{quote_identifier(index_name)})").filter_map { |row| row['name'] }
        end
      end
    end
  end
end
