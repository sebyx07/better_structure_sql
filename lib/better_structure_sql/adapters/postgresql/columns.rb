# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Table columns: types, defaults, identity, generation expressions, collations
      module Columns
        # Rewrites format_type output into the short type names used in dumps
        TYPE_ALIASES = [
          [/\Acharacter varying/, 'varchar'],
          [/\Acharacter(?=\(|\[|\z)/, 'char'],
          [/\Atimestamp(\(\d+\))? without time zone/, 'timestamp\1'],
          [/\Atimestamp(\(\d+\))? with time zone/, 'timestamptz\1'],
          [/\Atime(\(\d+\))? without time zone/, 'time\1']
        ].freeze

        private

        # Batch fetch all columns for multiple tables
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param oids [Array<Integer>] Table oids
        # @return [Hash<Integer, Array<Hash>>] Hash of table oid => array of column hashes
        def fetch_all_columns(connection, oids)
          query = <<~SQL.squish
            SELECT
              a.attrelid AS table_oid,
              a.attname AS column_name,
              format_type(a.atttypid, a.atttypmod) AS data_type,
              pg_get_expr(ad.adbin, ad.adrelid) AS expression,
              NOT a.attnotnull AS nullable,
              a.attidentity AS identity,
              a.attgenerated AS generated,
              a.attislocal AS local,
              CASE WHEN a.attcollation <> t.typcollation THEN quote_ident(co.collname) END AS collation,
              seq.seqstart, seq.seqincrement, seq.seqmin, seq.seqmax, seq.seqcache, seq.seqcycle
            FROM pg_attribute a
            JOIN pg_type t ON t.oid = a.atttypid
            LEFT JOIN pg_collation co ON co.oid = a.attcollation
            LEFT JOIN pg_attrdef ad ON ad.adrelid = a.attrelid AND ad.adnum = a.attnum
            LEFT JOIN pg_depend dep ON dep.refobjid = a.attrelid AND dep.refobjsubid = a.attnum
              AND dep.classid = 'pg_class'::regclass AND dep.deptype = 'i' AND a.attidentity <> ''
            LEFT JOIN pg_sequence seq ON seq.seqrelid = dep.objid
            WHERE a.attrelid IN (#{oid_list(oids)})
              AND a.attnum > 0
              AND NOT a.attisdropped
            ORDER BY a.attrelid, a.attnum
          SQL

          result = Hash.new { |hash, key| hash[key] = [] }
          connection.select_all(query).each do |row|
            result[row['table_oid']] << build_column(row)
          end
          result
        end

        # Build a column hash from a column row
        #
        # @param row [Hash] Row from fetch_all_columns
        # @return [Hash] Column metadata
        def build_column(row)
          generated = row['generated'].presence
          {
            name: row['column_name'],
            type: normalize_type(row['data_type']),
            default: generated ? nil : row['expression'],
            nullable: row['nullable'],
            collation: row['collation'],
            generated: generated && { expression: row['expression'], kind: generated == 's' ? 'STORED' : 'VIRTUAL' },
            identity: row['identity'].presence && build_identity(row),
            local: row['local']
          }
        end

        # Build identity column metadata
        #
        # @param row [Hash] Row from fetch_all_columns
        # @return [Hash] Identity metadata with :generation and sequence options
        def build_identity(row)
          {
            generation: row['identity'] == 'a' ? 'ALWAYS' : 'BY DEFAULT',
            start_value: row['seqstart'],
            increment: row['seqincrement'],
            min_value: row['seqmin'],
            max_value: row['seqmax'],
            cache_size: row['seqcache'],
            cycle: row['seqcycle']
          }
        end

        # Shorten format_type output to the type names used in dumps
        #
        # @param type [String] format_type output (e.g. "character varying(255)[]")
        # @return [String] Normalized type (e.g. "varchar(255)[]")
        def normalize_type(type)
          TYPE_ALIASES.reduce(type) { |result, (pattern, replacement)| result.sub(pattern, replacement) }
        end
      end
    end
  end
end
