# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Sqlite
      # Foreign keys (inline in CREATE TABLE; exposed for introspection)
      module ForeignKeys
        # Fetch all foreign keys from the database
        #
        # PRAGMA foreign_key_list reports one row per column and numbers keys in
        # reverse declaration order; keys are regrouped (composite keys become a
        # single entry listing their columns) and returned in declaration
        # order so a dump/load cycle keeps the original order.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of foreign key hashes with :table, :name, :columns, :foreign_table, :foreign_columns, :on_update, :on_delete
        def fetch_foreign_keys(connection)
          fetch_table_names(connection).flat_map do |table_name|
            connection.execute("PRAGMA foreign_key_list(#{quote_identifier(table_name)})")
                      .group_by { |row| row['id'] }
                      .sort_by { |id, _rows| -id }
                      .map { |_id, rows| build_foreign_key(table_name, rows.sort_by { |row| row['seq'] }) }
          end
        end

        private

        # Build a foreign key hash from PRAGMA foreign_key_list rows of one key
        #
        # @param table_name [String] Referencing table
        # @param rows [Array<Hash>] Rows of one foreign key, in column order
        # @return [Hash] Foreign key hash
        def build_foreign_key(table_name, rows)
          columns = rows.pluck('from')
          first = rows.first

          {
            table: table_name,
            name: "fk_#{table_name}_#{first['table']}_#{columns.join('_')}", # SQLite does not expose FK names
            columns:,
            foreign_table: first['table'],
            foreign_columns: rows.pluck('to'),
            on_update: first['on_update'],
            on_delete: first['on_delete']
          }
        end
      end
    end
  end
end
