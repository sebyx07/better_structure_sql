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
        # @return [Array<Hash>] Array of sequence hashes with :name, :schema, :data_type, :start_value, :increment, :min_value, :max_value, :cache_size, :cycle
        def fetch_sequences(connection)
          query = <<~SQL.squish
            SELECT
              s.sequencename,
              s.schemaname,
              s.data_type::text AS data_type,
              s.start_value,
              s.increment_by,
              s.min_value,
              s.max_value,
              s.cache_size,
              s.cycle
            FROM pg_sequences s
            JOIN pg_namespace n ON n.nspname = s.schemaname
            JOIN pg_class c ON c.relname = s.sequencename AND c.relnamespace = n.oid
            WHERE s.schemaname = '#{DUMPED_SCHEMA}'
              AND NOT EXISTS (
                SELECT 1 FROM pg_depend d
                WHERE d.classid = 'pg_class'::regclass AND d.objid = c.oid AND d.deptype IN ('e', 'i')
              )
            ORDER BY s.sequencename
          SQL

          connection.select_all(query).map { |row| build_sequence(row) }
        end

        private

        # Build a sequence hash from a pg_sequences row
        #
        # @param row [Hash] Row from fetch_sequences
        # @return [Hash] Sequence metadata
        def build_sequence(row)
          {
            name: row['sequencename'],
            schema: row['schemaname'],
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
