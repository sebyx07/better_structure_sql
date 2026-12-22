# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Foreign keys
      module ForeignKeys
        # Fetch all foreign keys from the database
        #
        # Foreign keys cloned onto partitions are skipped; the parent's constraint recreates them.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of foreign key hashes with :table, :schema, :name, :definition
        def fetch_foreign_keys(connection)
          query = <<~SQL.squish
            SELECT
              c.relname AS table_name,
              n.nspname AS schema_name,
              con.conname AS constraint_name,
              pg_get_constraintdef(con.oid) AS definition
            FROM pg_constraint con
            JOIN pg_class c ON c.oid = con.conrelid
            JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE con.contype = 'f'
              AND con.conparentid = 0
              AND n.nspname = '#{DUMPED_SCHEMA}'
              AND #{not_extension_member('c.oid')}
            ORDER BY c.relname, con.conname
          SQL

          connection.select_all(query).map do |row|
            {
              table: row['table_name'],
              schema: row['schema_name'],
              name: row['constraint_name'],
              definition: row['definition']
            }
          end
        end
      end
    end
  end
end
