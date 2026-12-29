# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Table settings that need the table and its indexes to exist
      module TableSettings
        # Fetch replica identities, clustering indexes, the NOT VALID constraints of inheritance parents and the
        # statistics targets of constraint indexes
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] One hash per setting, each with :table and either :constraint (:name, :definition),
        #   :replica_identity ('FULL', 'NOTHING' or 'USING INDEX' with :index), :cluster_index or
        #   :statistics_targets (hashes with :index, :position and :target, to be set in this order)
        def fetch_table_settings(connection)
          fetch_late_constraints(connection) + fetch_index_settings(connection) + fetch_constraint_index_targets(connection)
        end

        private

        # A replica identity whose index was dropped behaves like NOTHING
        def fetch_index_settings(connection)
          query = <<~SQL.squish
            SELECT
              c.relname AS table_name,
              CASE WHEN c.relreplident = 'f' THEN 'FULL'
                   WHEN c.relreplident = 'i' AND identity.relname IS NOT NULL THEN 'USING INDEX'
                   WHEN c.relreplident IN ('i', 'n') THEN 'NOTHING' END AS replica_identity,
              identity.relname AS identity_index,
              clustered.relname AS cluster_index
            FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            LEFT JOIN pg_index ii ON ii.indrelid = c.oid AND ii.indisreplident
            LEFT JOIN pg_class identity ON identity.oid = ii.indexrelid
            LEFT JOIN pg_index ci ON ci.indrelid = c.oid AND ci.indisclustered
            LEFT JOIN pg_class clustered ON clustered.oid = ci.indexrelid
            WHERE c.relkind IN ('r', 'p')
              AND n.nspname = '#{DUMPED_SCHEMA}'
              AND (c.relreplident IN ('f', 'n', 'i') OR clustered.oid IS NOT NULL)
              AND #{not_extension_member('c.oid')}
            ORDER BY c.relname
          SQL

          connection.select_all(query).flat_map do |row|
            identity = { table: row['table_name'], replica_identity: row['replica_identity'], index: row['identity_index'] }
            cluster = { table: row['table_name'], cluster_index: row['cluster_index'] }
            [(identity.compact if row['replica_identity']), (cluster if row['cluster_index'])].compact
          end
        end

        # Statistics targets of EXCLUDE constraints, the only ones that can have an expression. {Indexes} has the others.
        #
        # PostgreSQL 17+ has such constraints on partitioned tables. The partitions come with the setting of their root.
        def fetch_constraint_index_targets(connection)
          rows = connection.select_all(<<~SQL.squish).to_a
            SELECT ic.oid, inh.inhparent AS parent_oid, ic.relname AS index_name, t.relname AS table_name,
              (SELECT json_object_agg(a.attnum, a.attstattarget) FROM pg_attribute a WHERE a.attrelid = ic.oid AND a.attstattarget >= 0) AS targets
            FROM pg_constraint con
            JOIN pg_index i ON i.indexrelid = con.conindid AND i.indexprs IS NOT NULL
            JOIN pg_class ic ON ic.oid = i.indexrelid
            JOIN pg_class t ON t.oid = i.indrelid
            LEFT JOIN pg_inherits inh ON inh.inhrelid = ic.oid
            WHERE con.contype = 'x' AND #{dumped_relation('t')}
            ORDER BY t.relname, ic.relname
          SQL

          oids = rows.to_set { |row| row['oid'] }
          partitions, roots = rows.partition { |row| oids.include?(row['parent_oid']) }
          partitions = partitions.group_by { |row| row['parent_oid'] }
          roots.filter_map do |row|
            targets = changed_targets(row, partitions)
            { table: row['table_name'], statistics_targets: targets } if targets.any?
          end
        end

        # ALTER INDEX passes a target on to the indexes of the partitions, so what they have of their own comes later
        #
        # @param inherited [Hash<String, Integer>] Key position => target the statements before have set
        def changed_targets(row, partitions, inherited = {})
          own = JSON.parse(row['targets'] || '{}')
          positions = (own.keys | inherited.keys).reject { |position| own[position] == inherited[position] }.sort_by(&:to_i)

          positions.map { |position| { index: row['index_name'], position: position.to_i, target: own.fetch(position, -1) } } +
            partitions.fetch(row['oid'], []).flat_map { |partition| changed_targets(partition, partitions, own) }
        end

        def fetch_late_constraints(connection)
          query = <<~SQL.squish
            SELECT c.relname AS table_name, con.conname AS name, pg_get_constraintdef(con.oid) AS definition
            FROM pg_constraint con
            JOIN pg_class c ON c.oid = con.conrelid
            JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname = '#{DUMPED_SCHEMA}'
              AND #{added_after_children('con')}
              AND #{not_extension_member('c.oid')}
            ORDER BY c.relname, con.conname
          SQL

          connection.select_all(query).map do |row|
            { table: row['table_name'], constraint: { name: row['name'], definition: constraint_definition(row) } }
          end
        end
      end
    end
  end
end
