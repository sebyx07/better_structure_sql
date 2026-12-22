# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Foreign keys
      module ForeignKeys
        # Fetch all foreign keys from the database
        #
        # The foreign key of a partitioned table recreates those of its partitions. One that has
        # another name or state there is returned before it: PostgreSQL then adopts it instead of
        # creating its own.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of foreign key hashes with :table, :schema, :name, :definition and
        #   :level (it needs the keys of lower levels to exist)
        def fetch_foreign_keys(connection)
          rows = connection.select_all(foreign_keys_query).to_a
          inherited = rows.select { |row| row['parent_oid'] }.group_by { |row| row['parent_oid'] }

          rows.reject { |row| row['parent_oid'] }.flat_map { |row| with_own_partition_keys(row, inherited) }.map do |row|
            {
              table: row['table_name'],
              schema: row['schema_name'],
              name: row['constraint_name'],
              definition: row['definition'],
              level: row['level']
            }
          end
        end

        private

        # SQL query for foreign keys, without the internal ones a table gets for each
        # partition of the table it references
        #
        # confdelsetcols, the columns of ON DELETE SET NULL (...), does not exist before PostgreSQL 15.
        #
        # @return [String] SQL query string
        def foreign_keys_query
          <<~SQL.squish
            SELECT
              con.oid,
              parent.oid AS parent_oid,
              c.relname AS table_name,
              n.nspname AS schema_name,
              con.conname AS constraint_name,
              con.convalidated AS validated,
              to_jsonb(con) -> 'confdelsetcols' = to_jsonb(parent) -> 'confdelsetcols' AND NOT con.connoinherit AS copied_set_columns,
              pg_get_constraintdef(con.oid) AS definition
            FROM pg_constraint con
            JOIN pg_class c ON c.oid = con.conrelid
            JOIN pg_namespace n ON n.oid = c.relnamespace
            LEFT JOIN pg_constraint parent ON parent.oid = con.conparentid
            WHERE con.contype = 'f'
              AND parent.conrelid IS DISTINCT FROM con.conrelid
              AND n.nspname = '#{DUMPED_SCHEMA}'
              AND #{not_extension_member('c.oid')}
            ORDER BY c.relname, con.conname
          SQL
        end

        # @param row [Hash] Row of a foreign key
        # @param inherited [Hash<Integer, Array<Hash>>] Rows of the partitions' foreign keys by parent oid
        # @return [Array<Hash>] Rows of the partitions' keys that differ from their parent, then the row itself, with their 'level'
        def with_own_partition_keys(row, inherited)
          own = inherited.fetch(row['oid'], []).flat_map do |partition|
            *nested, key = with_own_partition_keys(partition.merge('definition' => partition_definition(partition, row)), inherited)
            key.values_at('constraint_name', 'definition') == row.values_at('constraint_name', 'definition') ? nested : [*nested, key]
          end
          [*own, row.merge('level' => own.empty? ? 0 : own.pluck('level').max + 1)]
        end

        # Definition of a partition's key
        #
        # PostgreSQL copies the column numbers of ON DELETE SET NULL (...) from the parent without translating them,
        # and then prints other columns where the partition numbers its own differently. With the numbers of the
        # parent, the key has the definition of the parent; only its validity can differ. A key the partition had
        # before (connoinherit) has numbers of its own. The mark is missing when the partition is partitioned itself.
        def partition_definition(partition, parent)
          return partition['definition'] unless partition['copied_set_columns']

          partition['validated'] ? parent['definition'].delete_suffix(' NOT VALID') : parent['definition']
        end
      end
    end
  end
end
