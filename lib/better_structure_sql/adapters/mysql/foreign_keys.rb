# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Foreign keys
      module ForeignKeys
        # Fetch all foreign keys from the current database
        #
        # Composite foreign keys are returned as one entry whose :columns and
        # :foreign_columns list the columns in key order.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of foreign key hashes with :table, :name, :columns, :foreign_table, :foreign_columns, :on_update, :on_delete
        def fetch_foreign_keys(connection)
          rows = connection.select_rows(<<~SQL.squish)
            SELECT
              kcu.TABLE_NAME,
              kcu.CONSTRAINT_NAME,
              kcu.COLUMN_NAME,
              kcu.REFERENCED_TABLE_NAME,
              kcu.REFERENCED_COLUMN_NAME,
              rc.UPDATE_RULE,
              rc.DELETE_RULE
            FROM information_schema.KEY_COLUMN_USAGE kcu
            JOIN information_schema.REFERENTIAL_CONSTRAINTS rc
              ON rc.CONSTRAINT_SCHEMA = kcu.TABLE_SCHEMA
              AND rc.TABLE_NAME = kcu.TABLE_NAME
              AND rc.CONSTRAINT_NAME = kcu.CONSTRAINT_NAME
            WHERE kcu.TABLE_SCHEMA = DATABASE()
              AND kcu.REFERENCED_TABLE_NAME IS NOT NULL
            ORDER BY kcu.TABLE_NAME, kcu.CONSTRAINT_NAME, kcu.ORDINAL_POSITION
          SQL

          rows.group_by { |row| row[0..1] }.map { |(table, name), key_rows| build_foreign_key(table, name, key_rows) }
        end

        private

        # Build a foreign key hash from its KEY_COLUMN_USAGE rows (one per column)
        #
        # @return [Hash] Foreign key hash
        def build_foreign_key(table, name, key_rows)
          _table, _name, _column, foreign_table, _foreign_column, on_update, on_delete = key_rows.first

          {
            table:,
            name:,
            columns: key_rows.pluck(2),
            foreign_table:,
            foreign_columns: key_rows.pluck(4),
            on_update:,
            on_delete:
          }
        end
      end
    end
  end
end
