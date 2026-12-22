# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Table settings that need the table and its indexes to exist
      module TableSettings
        # Fetch replica identities, clustering indexes and the NOT VALID constraints of inheritance parents
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] One hash per setting, each with :table and either :constraint (:name, :definition),
        #   :replica_identity ('FULL', 'NOTHING' or 'USING INDEX' with :index) or :cluster_index
        def fetch_table_settings(connection)
          fetch_late_constraints(connection) + fetch_index_settings(connection)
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
