# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Tables, partitions, inheritance and the sequences their columns own
      module Tables
        # Fetch all tables from the database
        #
        # Partitions are not returned at the top level: each partition is nested under its
        # parent's :partitions so it is always created after the parent. Only a partition whose
        # parent is not dumped (it lives in another schema) stays at the top level.
        # Batches all table metadata queries to avoid N+1 queries.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of table hashes with :name, :schema, :columns, :primary_key, :constraints
        def fetch_tables(connection)
          table_rows = connection.select_all(tables_query).to_a
          return [] if table_rows.empty?

          parents = table_rows.to_h { |row| [row['oid'], JSON.parse(row['parents'] || '[]', symbolize_names: true)] }
          # A child is compared with its parents, also with those in other schemas
          oids = parents.keys | parents.values.flatten.pluck(:oid)
          columns = fetch_all_columns(connection, oids)
          constraints = fetch_all_constraints(connection, oids)
          sequences = fetch_owned_sequences(connection, oids)
          partitions, others = table_rows.partition { |row| row['partition'] }
          adopt_orphaned_constraints(constraints, parents.slice(*others.pluck('oid')))
          link_not_null_constraints(columns, constraints, parents)
          mark_generated_keys(partitions.map { |row| [row['table_name'], row['oid'], parents[row['oid']].first&.fetch(:oid)] }, constraints)
          constraints.each_value { |list| mark_late_keys(list) }

          tables = table_rows.to_h do |row|
            [row['oid'], build_table(row, parents[row['oid']], columns, constraints, sequences)]
          end
          nest_partitions(table_rows, tables)
        end

        private

        # SQL query for regular and partitioned tables, with persistence, storage
        # parameters (WITH (...)) and the parents of partitions and inheritance children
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
              NULLIF(parent_ns.nspname, '#{DUMPED_SCHEMA}') AS parent_schema,
              c.relpersistence = 'u' AS unlogged,
              CASE WHEN c.reloftype <> 0 THEN format_type(c.reloftype, NULL) END AS of_type,
              am.amname AS access_method,
              parent_am.amname AS parent_access_method,
              NULLIF(concat_ws(', ', #{options_list('c.reloptions')}, #{options_list('toast.reloptions', prefix: 'toast.')}), '')
                AS storage_parameters,
              (
                SELECT json_agg(json_build_object('oid', p.oid::bigint, 'schema', pn.nspname, 'name', p.relname) ORDER BY i.inhseqno)
                FROM pg_inherits i
                JOIN pg_class p ON p.oid = i.inhparent
                JOIN pg_namespace pn ON pn.oid = p.relnamespace
                WHERE i.inhrelid = c.oid
              ) AS parents,
              (
                SELECT json_agg(p.relname ORDER BY i.inhseqno)
                FROM pg_inherits i
                JOIN pg_class p ON p.oid = i.inhparent
                WHERE i.inhrelid = c.oid AND NOT c.relispartition AND p.relnamespace = c.relnamespace
              ) AS inherits
            FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            LEFT JOIN pg_inherits inh ON inh.inhrelid = c.oid AND c.relispartition
            LEFT JOIN pg_class parent ON parent.oid = inh.inhparent
            LEFT JOIN pg_namespace parent_ns ON parent_ns.oid = parent.relnamespace
            LEFT JOIN pg_am am ON am.oid = c.relam
            LEFT JOIN pg_am parent_am ON parent_am.oid = parent.relam
            LEFT JOIN pg_class toast ON toast.oid = c.reltoastrelid
            WHERE c.relkind IN ('r', 'p')
              AND n.nspname = '#{DUMPED_SCHEMA}'
              AND #{not_extension_member('c.oid')}
            ORDER BY c.relname
          SQL
        end

        # Build a table hash from its row and batched metadata
        #
        # @param row [Hash] Row from tables_query
        # @param parents [Array<Hash>] :oid, :schema and :name of the tables it is a partition or child of
        # @param columns [Hash<Integer, Array<Hash>>] Columns by table oid
        # @param constraints [Hash<Integer, Array<Hash>>] Constraints by table oid
        # @param sequences [Hash<Integer, Array<Hash>>] Owned sequences by table oid
        # @return [Hash] Table metadata
        def build_table(row, parents, columns, constraints, sequences)
          oid = row['oid']
          parent_columns = parents.map { |parent| columns[parent[:oid]] }
          partition = partition_mode(row, columns[oid], constraints[oid], parent_columns.flatten)
          inherited = partition ? {} : inherited_columns(parent_columns)
          table_constraints = dumped_constraints(
            constraints[oid], partition ? parents.flat_map { |parent| constraints[parent[:oid]] } : [], partition,
            columns[oid].filter_map { |column| named_not_null(column, inherited[column[:name]]) }
          )
          primary_key = table_constraints.find { |constraint| constraint[:type] == :primary_key }
          settings = column_settings(columns[oid], inherited, partition)
          # A reload can move the columns of an inheritance child, see docs/known-limits.md
          settings = settings.sort_by { |setting| setting[:column] } if inherited.any?

          {
            name: row['table_name'],
            schema: row['table_schema'],
            of_type: row['of_type'],
            columns: listed_columns(columns[oid], inherited, partition),
            column_settings: settings,
            parent_settings: parent_settings(columns[oid], inherited, parents.zip(parent_columns)),
            primary_key: primary_key ? primary_key[:columns] : [],
            primary_key_name: primary_key&.dig(:name),
            primary_key_definition: primary_key && special_primary_key(primary_key),
            primary_key_added: primary_key&.dig(:added),
            constraints: (table_constraints - [primary_key]).map { |constraint| constraint_metadata(constraint) },
            partition_key: stable_sql(row['partition_key']),
            partition_of: row['parent_name'],
            partition_of_schema: row['parent_schema'],
            partition_bound: stable_sql(row['partition_bound']),
            attached: partition == :attached,
            partitions: [],
            owned_sequences: sequences[oid],
            unlogged: row['unlogged'],
            access_method: chosen_access_method(row, partition),
            storage_parameters: row['storage_parameters'],
            inherits: JSON.parse(row['inherits'] || '[]'),
            parents: row['partition'] ? [] : parents.map { |parent| parent.slice(:schema, :name) }
          }
        end

        # How a partition is created
        #
        # @return [Symbol, nil] :of when CREATE TABLE ... PARTITION OF recreates it, :attached when it differs from
        #   its parent in a way only a table of its own can have, nil when the table is not a partition
        def partition_mode(row, columns, constraints, parent_columns)
          return unless row['partition']

          same_keys = constraints.all? { |constraint| !inherited_key?(constraint) || constraint[:generated] }
          same_keys && same_columns_as_parent?(columns, parent_columns) ? :of : :attached
        end

        # Access method CREATE TABLE has to name. Only PARTITION OF takes the one of the parent (PostgreSQL 17+)
        def chosen_access_method(row, partition)
          default = (row['parent_access_method'] if partition == :of) || 'heap'
          row['access_method'] unless row['access_method'] == default
        end

        # What to change about parents that disagree about a column while their child is created
        #
        # They can only come to disagree once the child exists: CREATE TABLE ... INHERITS rejects them, for storage
        # and compression even when the child lists the column. The first parent that has a setting keeps it.
        #
        # @param columns [Array<Hash>] Columns of the child
        # @param inherited [Hash<String, Hash>] What the parents give the child, from inherited_columns
        # @param parents [Array<Array(Hash, Array<Hash>)>] Each parent (:schema, :name) with its columns
        # @return [Array<Hash>] :schema and :name of a parent, :column, :setting (as in :column_settings) and its value
        #   :during the creation of the child and :after it
        def parent_settings(columns, inherited, parents)
          return [] unless parents.many?

          defined = columns.select { |column| column[:local] && (column[:default] || column[:generated]) }.pluck(:name)
          parents.flat_map do |parent, parent_columns|
            parent_columns.flat_map do |column|
              name = column[:name]
              conflicts = (shared_settings(column).to_a - shared_settings(inherited[name]).to_a).to_h
              conflicts = conflicts.except(:default, :expression) if defined.include?(name)
              conflicts.map do |setting, after|
                # Not the expression of another parent: it can name a column this one does not have
                during = { storage: inherited[name][:storage], compression: 'default', expression: 'NULL' }[setting]
                { **parent.slice(:schema, :name), column: name, setting:, during:, after: }
              end
            end
          end
        end

        def shared_settings(column)
          column.slice(:default, :storage, :compression).merge(expression: column.dig(:generated, :expression)).compact
        end

        # Move partitions under their parent table
        #
        # @param table_rows [Array<Hash>] Rows from tables_query
        # @param tables [Hash<Integer, Hash>] Table hashes by oid
        # @return [Array<Hash>] Top-level tables
        def nest_partitions(table_rows, tables)
          by_name = tables.values.index_by { |table| table[:name] }
          table_rows.filter_map do |row|
            table = tables[row['oid']]
            parent = by_name[row['parent_name']] if row['partition'] && row['parent_schema'].nil?
            next table unless parent

            parent[:partitions] << table
            nil
          end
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
