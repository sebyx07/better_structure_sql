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
          sequence_rows(connection).reject { |row| row['serial'] }.map { |row| build_sequence(row) }
        end

        private

        # Batch fetch the sequences owned by table columns (OWNED BY)
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Hash<Integer, Array<Hash>>] Hash of table oid => array of :sequence, :column hashes, with the
        #   :serial type of the column when {#fetch_sequences} leaves the sequence out
        def fetch_owned_sequences(connection)
          result = Hash.new { |hash, key| hash[key] = [] }
          sequence_rows(connection).select { |row| row['table_oid'] }.each do |row|
            result[row['table_oid']] << { sequence: row['sequencename'], column: row['column_name'], serial: row['serial'] }.compact
          end
          result
        end

        # Every sequence that is not the one of an identity column, with the 'serial' type of its column or nil
        #
        # A dump, which sees one snapshot, reads them once. So the statement of the sequence, its table and what waits
        # for that table always agree on whether the column is serial. {Dependencies#fetch_dependencies} comes first
        # there: it takes the type from the sequences that something needs before their table.
        #
        # @return [Array<Hash>] Rows of sequences_query
        def sequence_rows(connection)
          return @sequence_rows if @sequence_rows

          rows = connection.select_all(sequences_query).to_a.each do |row|
            serial = row['like_serial'] && row['sequencename'] == generated_name(row['table_name'], row['column_name'], 'seq')
            row['serial'] = (SERIAL_TYPES.fetch(row['data_type']) if serial)
          end
          @sequence_rows = rows if @dumping
          rows
        end

        # SQL query for sequences with the column that owns them
        #
        # :like_serial says whether CREATE TABLE makes the same sequence for a serial column, apart from its name.
        # What else uses the sequence does not matter: it waits for the table ({Dependencies}).
        #
        # The owner is looked up for one sequence at a time. Right after a load the server has no statistics and takes
        # all owners for a single row. Joined, it could read them again for every sequence.
        #
        # Not the view pg_sequences: it also reads the current value of every sequence, which
        # opens each one and locks it until the end of the transaction
        #
        # @return [String] SQL query string
        def sequences_query
          <<~SQL.squish
            SELECT
              c.oid,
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

        # @return [Array<String>] SQL conditions, NULL or false for a sequence without an owner
        def like_serial_conditions
          [
            "t.relkind IN ('r', 'p')", # foreign tables are not dumped
            't.reloftype = 0', # CREATE TABLE ... OF does not take the type of a column
            'a.attinhcount = 0', # the parent, or a partition that comes earlier, can use the sequence of a partition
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
