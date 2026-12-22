# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Indexes no constraint or partitioned parent recreates
      module Indexes
        # Fetch all indexes that are not created by a constraint or a parent partitioned index
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of index hashes with :schema, :table, :name, :definition
        def fetch_indexes(connection)
          query = <<~SQL.squish
            SELECT
              n.nspname AS schemaname,
              t.relname AS tablename,
              ic.relname AS indexname,
              ic.relkind = 'I' AS partitioned,
              pg_get_indexdef(i.indexrelid) AS indexdef
            FROM pg_index i
            JOIN pg_class ic ON ic.oid = i.indexrelid
            JOIN pg_class t ON t.oid = i.indrelid
            JOIN pg_namespace n ON n.oid = t.relnamespace
            WHERE n.nspname = '#{DUMPED_SCHEMA}'
              AND t.relkind IN ('r', 'p')
              AND NOT ic.relispartition
              AND NOT EXISTS (
                SELECT 1 FROM pg_constraint con
                WHERE con.conindid = i.indexrelid AND con.contype IN ('p', 'u', 'x')
              )
              AND #{not_extension_member('t.oid')}
            ORDER BY t.relname, ic.relname
          SQL

          connection.select_all(query).map do |row|
            {
              schema: row['schemaname'],
              table: row['tablename'],
              name: row['indexname'],
              definition: index_definition(row)
            }
          end
        end

        private

        # Render an index definition that recreates the index on every partition
        #
        # pg_get_indexdef renders indexes on partitioned tables as "ON ONLY", which
        # creates an invalid index until each partition index is attached.
        #
        # @param row [Hash] Row from fetch_indexes
        # @return [String] CREATE INDEX statement
        def index_definition(row)
          return row['indexdef'] unless row['partitioned']

          row['indexdef'].sub(' ON ONLY ', ' ON ')
        end
      end
    end
  end
end
