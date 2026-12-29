# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Indexes no constraint recreates
      module Indexes
        # pg_get_indexdef prints ON ONLY for a partitioned index, which keeps CREATE INDEX off the
        # partitions. Anchored: a name or a predicate may contain that text too.
        ON_ONLY = /\A(CREATE (?:UNIQUE )?INDEX (?:"(?:[^"]|"")+"|[^" ]+) ON )ONLY /

        # What PostgreSQL calls an operator expression, and AT TIME ZONE
        GENERIC_EXPRESSION_NAMES = %w[expr timezone].freeze

        private_constant :ON_ONLY, :GENERIC_EXPRESSION_NAMES

        # Fetch all indexes of tables that are not created by a constraint
        #
        # An index on a partitioned table is one CREATE INDEX, which also indexes every partition.
        # Where that would not restore the indexes the partitions have (a custom name, an own
        # setting, a partition without the index), they are listed in :partitions, to be created
        # one by one and attached.
        #
        # Invalid indexes are skipped: a failed CREATE INDEX CONCURRENTLY leaves them behind, and
        # recreating one would give every other database a working index this one does not have.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of index hashes with :schema, :table, :name, :definition, :clustered,
        #   :statistics_targets (key position => target) and, for the case above, :partitions
        #   (index hashes; :definition is nil when a constraint creates the index)
        def fetch_indexes(connection)
          fetch_indexes_on(connection, %w[r p])
        end

        private

        # Fetch the indexes of relations of the given kinds
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param relkinds [Array<String>] pg_class relkind codes
        # @return [Array<Hash>] As {#fetch_indexes}
        def fetch_indexes_on(connection, relkinds)
          rows = connection.select_all(indexes_query(relkinds)).reject { |row| row['invalid'] && !row['partitioned'] }
          attached = rows.select { |row| row['parent_oid'] }.group_by { |row| row['parent_oid'] }
          unattached = rows.reject { |row| row['parent_oid'] }

          listed = partitions_to_list(unattached, attached)
          definitions = fetch_attached_definitions(connection, listed.values.flatten)
          unattached.reject { |row| row['from_constraint'] }.map do |row|
            next build_index_tree(row, attached, definitions) if listed.key?(row['oid'])

            build_index(row).then { |index| index.merge(definition: index[:definition].sub(ON_ONLY, '\1')) }
          end
        end

        # SQL query for the indexes of relations
        #
        # Constraint indexes are only returned for partitions, where one can be attached to a plain
        # index. :settings is what may differ between a partitioned index and an attached one.
        #
        # @param relkinds [Array<String>] pg_class relkind codes
        # @return [String] SQL query string
        def indexes_query(relkinds)
          <<~SQL.squish
            SELECT
              '#{DUMPED_SCHEMA}' AS schemaname,
              t.relname AS tablename,
              ic.relname AS indexname,
              ic.relkind = 'I' AS partitioned,
              i.indisunique AS unique,
              i.indisclustered AS clustered,
              NOT i.indisvalid AS invalid,
              con.oid IS NOT NULL AS from_constraint,
              ic.oid,
              inh.inhparent AS parent_oid,
              CASE WHEN ic.relkind = 'I' THEN (
                SELECT count(*)
                FROM pg_inherits p
                JOIN pg_class partition ON partition.oid = p.inhrelid
                WHERE p.inhparent = t.oid AND partition.relkind IN ('r', 'p') AND partition.relnamespace = t.relnamespace
              ) END AS partition_count,
              CASE WHEN inh.inhparent IS NULL AND con.oid IS NULL THEN pg_get_indexdef(ic.oid) END AS indexdef,
              CASE WHEN i.indexprs IS NOT NULL THEN (
                SELECT json_object_agg(a.attnum, a.attstattarget ORDER BY a.attnum)
                FROM pg_attribute a
                WHERE a.attrelid = ic.oid AND a.attstattarget >= 0
              ) END AS statistics_targets,
              CASE WHEN ic.relkind = 'I' OR t.relispartition THEN (
                SELECT string_agg(COALESCE(col.attname, a.attname), '_' ORDER BY a.attnum)
                FROM pg_attribute a
                LEFT JOIN pg_attribute col ON col.attrelid = i.indrelid AND col.attnum = i.indkey[a.attnum - 1]
                WHERE a.attrelid = ic.oid
              ) END AS key_columns,
              CASE WHEN ic.relkind = 'I' AND i.indexprs IS NOT NULL THEN (
                SELECT json_agg(json_build_array(COALESCE(col.attname, a.attname),
                                                 CASE WHEN col.attname IS NULL THEN pg_get_indexdef(ic.oid, a.attnum, false) END) ORDER BY a.attnum)
                FROM pg_attribute a
                LEFT JOIN pg_attribute col ON col.attrelid = i.indrelid AND col.attnum = i.indkey[a.attnum - 1]
                WHERE a.attrelid = ic.oid
              ) END AS key_expressions,
              CASE WHEN ic.relkind = 'I' OR t.relispartition THEN (
                SELECT json_build_array(i.indoption::text, i.indclass::text, ic.reloptions,
                                        json_agg(json_build_array(a.attoptions, a.attstattarget) ORDER BY a.attnum))
                FROM pg_attribute a
                WHERE a.attrelid = ic.oid
              )::text END AS settings
            FROM pg_index i
            JOIN pg_class ic ON ic.oid = i.indexrelid
            JOIN pg_class t ON t.oid = i.indrelid
            LEFT JOIN pg_inherits inh ON inh.inhrelid = ic.oid
            LEFT JOIN pg_constraint con ON con.conindid = ic.oid AND con.contype IN ('p', 'u', 'x')
            WHERE t.relnamespace = '#{DUMPED_SCHEMA}'::regnamespace
              AND t.relkind IN (#{relkinds.map { |kind| "'#{kind}'" }.join(', ')})
              AND (con.oid IS NULL OR t.relispartition)
              AND #{not_extension_member('t.oid')}
            ORDER BY t.relname, ic.relname
          SQL
        end

        # Finds the partitioned indexes whose partitions' indexes have to be listed
        #
        # @param unattached [Array<Hash>] Rows of the indexes without a parent
        # @param attached [Hash<Integer, Array<Hash>>] Rows of attached indexes by parent oid
        # @return [Hash<Integer, Array<Hash>>] Index oid => rows of the indexes attached to it, at any level
        #
        # Whether a partition lacks its index is counted. The index is marked invalid then, but the
        # mark can outlive the reason, for example when that partition was detached.
        def partitions_to_list(unattached, attached)
          partitioned = unattached.select { |row| row['partitioned'] && !row['from_constraint'] }
          return {} if partitioned.empty?

          own_keys = unattached.to_set { |row| index_key(row, row) }
          partitioned.each_with_object({}) do |row, listed|
            partitions = attached_indexes(row, attached)
            complete = [row, *partitions].all? { |index| attached.fetch(index['oid'], []).size == index['partition_count'].to_i }
            listed[row['oid']] = partitions unless complete && restored_by_parent?(row, partitions, own_keys)
          end
        end

        # Whether CREATE INDEX on the partitioned table gives its partitions the indexes they have
        #
        # PostgreSQL creates them with the settings of the parent and the name <partition>_<columns>_idx,
        # cut or numbered when that is too long or taken: names that depend on what else exists count as
        # custom. On a partition that already has a matching index of its own it attaches that one instead,
        # so there the result would depend on which of the two is loaded first.
        def restored_by_parent?(index, partitions, own_keys)
          partitions.none? { |row| own_keys.include?(index_key(row, index)) } && partitions.all? do |row|
            row['from_constraint'] ||
              (row['settings'] == index['settings'] && row['indexname'] == "#{row['tablename']}_#{index['key_columns']}_idx" &&
                current_expression_names?(index))
          end
        end

        # Whether CREATE INDEX would name the expressions of an index as they are named now
        #
        # The name comes from the function, type or column in the expression, and stays when that column is
        # renamed. A name the expression does not contain any more may be such a former column. A name that
        # an earlier column of the index has gets a number.
        def current_expression_names?(index)
          earlier = []
          JSON.parse(index['key_expressions'] || '[]').all? do |name, expression|
            numbered = earlier.select { |other| name.match?(/\A#{Regexp.escape(other)}\d+\z/) }
            earlier << name
            expression.nil? || [name, *numbered].any? { |candidate| names_expression?(candidate, expression) }
          end
        end

        def names_expression?(name, expression)
          return true if GENERIC_EXPRESSION_NAMES.include?(name)

          expression.scan(/"((?:[^"]|"")*)"|([[:word:]$]+)/).any? { |quoted, word| quoted ? quoted.gsub('""', '"') == name : word.casecmp?(name) }
        end

        # Table, uniqueness and columns: what two indexes PostgreSQL considers a match have in common
        def index_key(table_row, index_row)
          [table_row['tablename'], index_row['unique'], index_row['key_columns']]
        end

        # Rows of the indexes attached to an index, at any level
        def attached_indexes(row, attached)
          attached.fetch(row['oid'], []).flat_map { |partition| [partition, *attached_indexes(partition, attached)] }
        end

        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param rows [Array<Hash>] Rows of attached indexes
        # @return [Hash<Integer, String>] Definitions by index oid, without those a constraint creates
        def fetch_attached_definitions(connection, rows)
          oids = rows.reject { |row| row['from_constraint'] }.pluck('oid')
          return {} if oids.empty?

          connection.select_rows(<<~SQL.squish).to_h
            SELECT indexrelid, pg_get_indexdef(indexrelid) FROM pg_index
            WHERE indexrelid IN (#{oid_list(oids)}) ORDER BY indexrelid
          SQL
        end

        def build_index(row, definition = row['indexdef'])
          {
            schema: row['schemaname'],
            table: row['tablename'],
            name: row['indexname'],
            definition: stable_sql(definition),
            clustered: row['clustered'],
            statistics_targets: JSON.parse(row['statistics_targets'] || '{}')
          }
        end

        def build_index_tree(row, attached, definitions)
          partitions = attached.fetch(row['oid'], []).map { |partition| build_index_tree(partition, attached, definitions) }
          build_index(row, row['indexdef'] || definitions[row['oid']]).merge(partitions:)
        end
      end
    end
  end
end
