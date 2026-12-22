# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Standalone and serial sequences
      module Sequences
        # Fetch standalone and serial sequences from the database
        #
        # Identity sequences are skipped: they are recreated by the identity column.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of sequence hashes with :name, :schema, :unlogged, :data_type, :start_value, :increment, :min_value, :max_value, :cache_size, :cycle
        def fetch_sequences(connection)
          # Not the view pg_sequences: it also reads the current value of every sequence, which
          # opens each one and locks it until the end of the transaction
          query = <<~SQL.squish
            SELECT
              c.relname AS sequencename,
              n.nspname AS schemaname,
              c.relpersistence = 'u' AS unlogged,
              s.seqtypid::regtype::text AS data_type,
              s.seqstart AS start_value,
              s.seqincrement AS increment_by,
              s.seqmin AS min_value,
              s.seqmax AS max_value,
              s.seqcache AS cache_size,
              s.seqcycle AS cycle
            FROM pg_sequence s
            JOIN pg_class c ON c.oid = s.seqrelid
            JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname = '#{DUMPED_SCHEMA}'
              AND NOT EXISTS (
                SELECT 1 FROM pg_depend d
                WHERE d.classid = 'pg_class'::regclass AND d.objid = c.oid AND d.deptype IN ('e', 'i')
              )
            ORDER BY c.relname
          SQL

          connection.select_all(query).map { |row| build_sequence(row) }
        end

        private

        # Build a sequence hash from a pg_sequence row
        #
        # @param row [Hash] Row from fetch_sequences
        # @return [Hash] Sequence metadata
        def build_sequence(row)
          {
            name: row['sequencename'],
            schema: row['schemaname'],
            unlogged: row['unlogged'],
            data_type: row['data_type'],
            start_value: row['start_value'],
            increment: row['increment_by'],
            min_value: row['min_value'],
            max_value: row['max_value'],
            cache_size: row['cache_size'],
            cycle: row['cycle']
          }
        end
      end
    end
  end
end
