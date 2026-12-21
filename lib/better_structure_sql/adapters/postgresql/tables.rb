# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Tables, partitions, inheritance and the sequences their columns own
      module Tables
        # Fetch all tables from the database
        #
        # Partitions are not returned at the top level: each partition is nested under
        # its parent's :partitions so it is always created after the parent.
        # Batches all table metadata queries to avoid N+1 queries.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of table hashes with :name, :schema, :columns, :primary_key, :constraints
        def fetch_tables(connection)
          table_rows = connection.select_all(tables_query).to_a
          return [] if table_rows.empty?

          oids = table_rows.pluck('oid')
          columns = fetch_all_columns(connection, oids)
          constraints = fetch_all_constraints(connection, oids)
          sequences = fetch_owned_sequences(connection, oids)

          tables = table_rows.to_h do |row|
            [row['oid'], build_table(row, columns, constraints, sequences)]
          end
          nest_partitions(table_rows, tables)
        end

        private

        # SQL query for regular and partitioned tables, with persistence, storage
        # parameters (WITH (...)) and the parents of inheritance children (INHERITS)
        #
        # @return [String] SQL query string
        def tables_query
          <<~SQL.squish
            SELECT
              c.oid,
              c.relname AS table_name,
              n.nspname AS table_schema,
              c.relispartition AS partition,
              CASE WHEN c.relkind = 'p' THEN pg_get_partkeydef(c.oid) END AS partition_key,
              pg_get_expr(c.relpartbound, c.oid) AS partition_bound,
              parent.relname AS parent_name,
              c.relpersistence = 'u' AS unlogged,
              (
                SELECT string_agg(o.option_name || '=' || CASE WHEN o.option_value ~ '^[A-Za-z0-9_.]+$'
                                                           THEN o.option_value ELSE quote_literal(o.option_value) END, ', ')
                FROM pg_options_to_table(c.reloptions) o
              ) AS storage_parameters,
              (
                SELECT json_agg(inherited.relname ORDER BY i.inhseqno)
                FROM pg_inherits i
                JOIN pg_class inherited ON inherited.oid = i.inhparent
                WHERE i.inhrelid = c.oid AND NOT c.relispartition
              ) AS inherits
            FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            LEFT JOIN pg_inherits inh ON inh.inhrelid = c.oid AND c.relispartition
            LEFT JOIN pg_class parent ON parent.oid = inh.inhparent
            WHERE c.relkind IN ('r', 'p')
              AND n.nspname = '#{DUMPED_SCHEMA}'
              AND #{not_extension_member('c.oid')}
            ORDER BY c.relname
          SQL
        end

        # Build a table hash from its row and batched metadata
        #
        # @param row [Hash] Row from tables_query
        # @param columns [Hash<Integer, Array<Hash>>] Columns by table oid
        # @param constraints [Hash<Integer, Array<Hash>>] Constraints by table oid
        # @param sequences [Hash<Integer, Array<Hash>>] Owned sequences by table oid
        # @return [Hash] Table metadata
        def build_table(row, columns, constraints, sequences)
          table_constraints = constraints[row['oid']]
          primary_key = table_constraints.find { |con| con[:type] == :primary_key }
          inherits = row['inherits'] ? JSON.parse(row['inherits']) : []

          {
            name: row['table_name'],
            schema: row['table_schema'],
            columns: local_columns(columns[row['oid']], inherits),
            primary_key: primary_key ? primary_key[:columns] : [],
            primary_key_name: primary_key&.dig(:name),
            constraints: table_constraints - [primary_key],
            partition_key: row['partition_key'],
            partition_of: row['parent_name'],
            partition_bound: row['partition_bound'],
            partitions: [],
            owned_sequences: sequences[row['oid']],
            unlogged: row['unlogged'],
            storage_parameters: row['storage_parameters'],
            inherits:
          }
        end

        # Columns an inheritance child defines itself; INHERITS recreates the rest
        #
        # @param columns [Array<Hash>] Column hashes with :local
        # @param inherits [Array<String>] Parent table names
        # @return [Array<Hash>] Column hashes without :local
        def local_columns(columns, inherits)
          columns = columns.select { |column| column[:local] } if inherits.any?
          columns.map { |column| column.except(:local) }
        end

        # Move partitions under their parent table
        #
        # @param table_rows [Array<Hash>] Rows from tables_query
        # @param tables [Hash<Integer, Hash>] Table hashes by oid
        # @return [Array<Hash>] Top-level tables
        def nest_partitions(table_rows, tables)
          by_name = tables.values.index_by { |table| table[:name] }
          table_rows.each do |row|
            by_name.fetch(row['parent_name'])[:partitions] << tables[row['oid']] if row['partition']
          end
          table_rows.reject { |row| row['partition'] }.map { |row| tables[row['oid']] }
        end

        # Batch fetch serial sequences owned by table columns (OWNED BY)
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param oids [Array<Integer>] Table oids
        # @return [Hash<Integer, Array<Hash>>] Hash of table oid => array of :sequence, :column hashes
        def fetch_owned_sequences(connection, oids)
          query = <<~SQL.squish
            SELECT dep.refobjid AS table_oid, s.relname AS sequence_name, a.attname AS column_name
            FROM pg_depend dep
            JOIN pg_class s ON s.oid = dep.objid AND s.relkind = 'S'
            JOIN pg_attribute a ON a.attrelid = dep.refobjid AND a.attnum = dep.refobjsubid
            WHERE dep.classid = 'pg_class'::regclass
              AND dep.refclassid = 'pg_class'::regclass
              AND dep.deptype = 'a'
              AND dep.refobjid IN (#{oid_list(oids)})
            ORDER BY s.relname
          SQL

          result = Hash.new { |hash, key| hash[key] = [] }
          connection.select_all(query).each do |row|
            result[row['table_oid']] << { sequence: row['sequence_name'], column: row['column_name'] }
          end
          result
        end
      end
    end
  end
end
