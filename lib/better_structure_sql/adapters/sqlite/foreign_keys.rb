# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Sqlite
      # Foreign keys (inline in CREATE TABLE; exposed for introspection)
      module ForeignKeys
        # One row per column. SQLite numbers the keys of a table in reverse declaration order and
        # reports the foreign table as the key spells it, which may differ in case from its name.
        # That table may be missing
        FOREIGN_KEYS_SQL = <<~SQL
          SELECT m.name AS table_name, f.id, coalesce(r.name, f."table") AS foreign_table, f."from" AS column_name,
                 f."to" AS foreign_column, f.on_update, f.on_delete
          FROM sqlite_master m
          JOIN pragma_foreign_key_list(m.name, 'main') f
          LEFT JOIN sqlite_master r ON r.type = 'table' AND r.name = f."table" COLLATE NOCASE
          WHERE m.type = 'table'
          ORDER BY m.name, f.id DESC, f.seq
        SQL
        private_constant :FOREIGN_KEYS_SQL

        # Fetch all foreign keys from the database
        #
        # The columns of a composite key are regrouped into a single entry. Keys are
        # returned in declaration order so a dump/load cycle keeps the original order.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of foreign key hashes with :table, :name, :columns, :foreign_table, :foreign_columns, :on_update, :on_delete
        def fetch_foreign_keys(connection)
          connection.select_all(FOREIGN_KEYS_SQL).group_by { |row| row.values_at('table_name', 'id') }
                    .map { |(table_name, _id), rows| build_foreign_key(table_name, rows) }
        end

        private

        # Build a foreign key hash from the rows of one key
        #
        # @param table_name [String] Referencing table
        # @param rows [Array<Hash>] Rows of one foreign key, in column order
        # @return [Hash] Foreign key hash
        def build_foreign_key(table_name, rows)
          columns = rows.pluck('column_name')
          first = rows.first

          {
            table: table_name,
            name: "fk_#{table_name}_#{first['foreign_table']}_#{columns.join('_')}", # SQLite does not expose FK names
            columns:,
            foreign_table: first['foreign_table'],
            foreign_columns: rows.pluck('foreign_column'),
            on_update: first['on_update'],
            on_delete: first['on_delete']
          }
        end
      end
    end
  end
end
