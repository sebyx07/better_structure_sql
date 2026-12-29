# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Standalone sequences and those of serial columns
      module Sequences
        # Column type => how CREATE TABLE spells a column of it with a sequence of its own
        SERIAL_TYPES = { 'bigint' => 'bigserial', 'integer' => 'serial', 'smallint' => 'smallserial' }.freeze

        private_constant :SERIAL_TYPES

        # Fetch the sequences that need a statement of their own
        #
        # The sequence of an identity column is recreated by the column, and so is the one of a column
        # whose table says that it is serial ({#fetch_owned_sequences}).
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of sequence hashes with :name, :schema, :unlogged, :data_type, :start_value, :increment, :min_value, :max_value, :cache_size, :cycle
        def fetch_sequences(connection)
          rows = sequence_rows(connection)
          @unclaimed_sequence_rows = rows if @dumping
          rows.reject { |row| row['serial'] }.map { |row| build_sequence(row) }
        end

        private

        # Batch fetch the sequences owned by table columns (OWNED BY)
        #
        # In a dump, which sees one snapshot, fetch_sequences comes first and leaves its rows for this call.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Hash<Integer, Array<Hash>>] Hash of table oid => array of :sequence, :column hashes, with the
        #   :serial type of the column when {#fetch_sequences} leaves the sequence out
        def fetch_owned_sequences(connection)
          rows = @unclaimed_sequence_rows || sequence_rows(connection)
          @unclaimed_sequence_rows = nil
          result = Hash.new { |hash, key| hash[key] = [] }
          rows.select { |row| row['table_oid'] }.each do |row|
            result[row['table_oid']] << { sequence: row['sequencename'], column: row['column_name'], serial: row['serial'] }.compact
          end
          result
        end

        # Every sequence that is not the one of an identity column. This is the one place that decides whether
        # its column is serial, so that a sequence is in exactly one part of a dump.
        #
        # @return [Array<Hash>] Rows of sequences_query, with the 'serial' type of the column or nil
        def sequence_rows(connection)
          connection.select_all(sequences_query).to_a.each do |row|
            serial = row['like_serial'] && row['sequencename'] == generated_name(row['table_name'], row['column_name'], 'seq')
            row['serial'] = (SERIAL_TYPES.fetch(row['data_type']) if serial)
          end
        end

        # SQL query for sequences with the column that owns them
        #
        # :like_serial says whether CREATE TABLE makes the same sequence for a serial column, apart from its
        # name. That is ruled out when something else in the dump uses it, and could be created before the table.
        #
        # Every other object is looked up by its oid, in a subquery of its own, for one sequence at a time. Right after a
        # load the server has no statistics and takes the owners, or the users, for a single row. Given the choice, it
        # then reads all of them again for every sequence: minutes instead of a second with 3,000 tables.
        #
        # Not the view pg_sequences: it also reads the current value of every sequence, which
        # opens each one and locks it until the end of the transaction
        #
        # @return [String] SQL query string
        def sequences_query
          <<~SQL.squish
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
              s.seqcycle AS cycle,
              owner.refobjid AS table_oid,
              t.relname AS table_name,
              a.attname AS column_name,
              #{like_serial_conditions.join(' AND ')} AS like_serial
            FROM pg_sequence s
            JOIN pg_class c ON c.oid = s.seqrelid
            JOIN pg_namespace n ON n.oid = c.relnamespace
            LEFT JOIN LATERAL (
              SELECT o.refobjid, o.refobjsubid
              FROM pg_depend o
              WHERE o.classid = 'pg_class'::regclass AND o.objid = c.oid
                AND o.refclassid = 'pg_class'::regclass AND o.refobjsubid > 0 AND o.deptype = 'a'
              LIMIT 1
            ) owner ON true
            LEFT JOIN pg_class t ON t.oid = owner.refobjid
            LEFT JOIN pg_attribute a ON a.attrelid = owner.refobjid AND a.attnum = owner.refobjsubid
            LEFT JOIN pg_attrdef ad ON ad.adrelid = owner.refobjid AND ad.adnum = owner.refobjsubid
            WHERE n.nspname = '#{DUMPED_SCHEMA}'
              AND NOT EXISTS (
                SELECT 1 FROM pg_depend d
                WHERE d.classid = 'pg_class'::regclass AND d.objid = c.oid AND d.deptype IN ('e', 'i')
              )
            ORDER BY c.relname
          SQL
        end

        # SQL query for what else in the dump uses the sequence c of the column owner, unless that always comes after the
        # tables: indexes and statistics (only those of a materialized view can come earlier), triggers, rules, policies
        #
        # What is not in the dump does not count, or the dump would change with it: temporary tables of any session,
        # other schemas, foreign tables, members of extensions, publications. Partitions and children do not count
        # either: they come after the table that owns the sequence.
        #
        # @return [String] SQL query string
        def sequence_users_query
          relation = dumped_relation('rel', %w[r p v m])
          <<~SQL.squish
            SELECT 1
            FROM pg_depend used
            WHERE used.refclassid = 'pg_class'::regclass AND used.refobjid = c.oid AND CASE used.classid
              WHEN 'pg_attrdef'::regclass THEN EXISTS (
                SELECT 1 FROM pg_attrdef def JOIN pg_class rel ON rel.oid = def.adrelid AND #{relation}
                WHERE def.oid = used.objid AND (def.adrelid, def.adnum) <> (owner.refobjid, owner.refobjsubid) AND NOT EXISTS (#{ancestors_query})
              )
              WHEN 'pg_rewrite'::regclass THEN EXISTS (
                SELECT 1 FROM pg_rewrite r JOIN pg_class rel ON rel.oid = r.ev_class AND #{relation} WHERE r.oid = used.objid AND r.ev_type = '1'
              )
              WHEN 'pg_constraint'::regclass THEN EXISTS (
                SELECT 1 FROM pg_constraint con JOIN pg_class rel ON rel.oid = con.conrelid AND #{relation} WHERE con.oid = used.objid
              ) OR EXISTS (
                SELECT 1 FROM pg_constraint con JOIN pg_type typ ON typ.oid = con.contypid AND #{dumped_type('typ')} WHERE con.oid = used.objid
              )
              WHEN 'pg_class'::regclass THEN EXISTS (
                SELECT 1 FROM pg_class rel WHERE rel.oid = used.objid AND #{relation}
              ) OR EXISTS (
                SELECT 1 FROM pg_index i JOIN pg_class rel ON rel.oid = i.indrelid AND #{relation}
                WHERE i.indexrelid = used.objid AND (i.indisexclusion OR rel.relkind = 'm')
              )
              WHEN 'pg_statistic_ext'::regclass THEN EXISTS (
                SELECT 1 FROM pg_statistic_ext st JOIN pg_class rel ON rel.oid = st.stxrelid AND #{dumped_relation('rel', %w[m])} WHERE st.oid = used.objid
              )
              WHEN 'pg_type'::regclass THEN EXISTS (SELECT 1 FROM pg_type typ WHERE typ.oid = used.objid AND #{dumped_type('typ')})
              WHEN 'pg_proc'::regclass THEN EXISTS (
                SELECT 1 FROM pg_proc p
                WHERE p.oid = used.objid AND p.pronamespace = '#{DUMPED_SCHEMA}'::regnamespace AND #{not_extension_member('p.oid', 'pg_proc')}
              )
              ELSE false END
          SQL
        end

        def dumped_type(type) = "#{type}.typnamespace = '#{DUMPED_SCHEMA}'::regnamespace AND #{not_extension_member("#{type}.oid", 'pg_type')}"

        # SQL query that finds the owner of the sequence among the ancestors of the table with the default def
        #
        # OFFSET 0 keeps each step a lookup by index: joined, the server could read all of pg_inherits every time.
        # UNION would find an ancestor once that is reached twice, but it reserves memory for thousands of rows each time.
        def ancestors_query
          <<~SQL.squish
            WITH RECURSIVE ancestor AS (
              SELECT inhparent AS oid FROM pg_inherits WHERE inhrelid = def.adrelid
              UNION ALL
              SELECT parent.inhparent
              FROM ancestor
              CROSS JOIN LATERAL (SELECT i.inhparent FROM pg_inherits i WHERE i.inhrelid = ancestor.oid OFFSET 0) parent
            )
            SELECT 1 FROM ancestor WHERE ancestor.oid = owner.refobjid
          SQL
        end

        # @return [Array<String>] SQL conditions, NULL or false for a sequence without an owner
        def like_serial_conditions
          [
            "t.relkind IN ('r', 'p')", # foreign tables are not dumped
            't.reloftype = 0', # CREATE TABLE ... OF does not take the type of a column
            '(t.relispartition OR a.attinhcount = 0)',
            'a.attnotnull',
            'a.atttypid = s.seqtypid',
            # PostgreSQL 14 has no unlogged sequences, so the one of an unlogged table is logged
            "(c.relpersistence = t.relpersistence OR current_setting('server_version_num')::integer < 150000)",
            's.seqstart = 1',
            's.seqincrement = 1',
            's.seqmin = 1',
            "s.seqmax = CASE s.seqtypid WHEN 'bigint'::regtype THEN #{(2**63) - 1} WHEN 'integer'::regtype THEN #{(2**31) - 1} ELSE #{(2**15) - 1} END",
            's.seqcache = 1',
            'NOT s.seqcycle',
            "pg_get_expr(ad.adbin, ad.adrelid) = format('nextval(%L::regclass)', c.oid::regclass)",
            # PostgreSQL 18+: a serial column has a valid not-null constraint that children inherit
            <<~SQL.squish,
              NOT EXISTS (
                SELECT 1 FROM pg_constraint con
                WHERE con.conrelid = t.oid AND con.contype = 'n' AND con.conkey[1] = a.attnum AND (con.connoinherit OR NOT con.convalidated)
              )
            SQL
            "NOT EXISTS (#{sequence_users_query})",
            not_extension_member('t.oid')
          ]
        end

        # Build a sequence hash from a pg_sequence row
        #
        # @param row [Hash] Row from sequences_query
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
