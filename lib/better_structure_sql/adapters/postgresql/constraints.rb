# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Primary key, unique, check and exclusion constraints
      module Constraints
        # With standard_conforming_strings on, only doubled quotes escape a character.
        VARCHAR_LITERAL = /'(?:[^']++|'')*+'::character varying/

        VARCHAR_ARRAY_CHECK = /\A(CHECK \(\(\((?:[a-z_][a-z_0-9$]*|"(?:[^"]++|"")*+")\)::text = ANY \()\(ARRAY\[(#{VARCHAR_LITERAL}(?:, #{VARCHAR_LITERAL})*+)\]\)::text\[\](\)\)\)(?: NO INHERIT)?(?: NOT (?:VALID|ENFORCED))?)\z/

        private_constant :VARCHAR_LITERAL, :VARCHAR_ARRAY_CHECK

        private

        # Batch fetch primary key, unique, check and exclusion constraints
        #
        # Constraints a partition or an inheritance child inherits from its parent are skipped.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param oids [Array<Integer>] Table oids
        # @return [Hash<Integer, Array<Hash>>] Hash of table oid => array of constraint hashes
        def fetch_all_constraints(connection, oids)
          query = <<~SQL.squish
            SELECT
              con.conrelid AS table_oid,
              con.conname AS name,
              pg_get_constraintdef(con.oid) AS definition,
              con.contype AS type,
              con.convalidated AS validated,
              (
                SELECT json_agg(a.attname ORDER BY k.position)
                FROM unnest(con.conkey) WITH ORDINALITY AS k(attnum, position)
                JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = k.attnum
              ) AS columns
            FROM pg_constraint con
            JOIN pg_class rel ON rel.oid = con.conrelid
            WHERE con.conrelid IN (#{oid_list(oids)})
              AND con.contype IN ('p', 'u', 'c', 'x')
              AND con.conparentid = 0
              AND con.conislocal
              AND (NOT rel.relispartition OR con.coninhcount = 0)
            ORDER BY con.conrelid, con.conname
          SQL

          result = Hash.new { |hash, key| hash[key] = [] }
          connection.select_all(query).each do |row|
            result[row['table_oid']] << {
              name: row['name'],
              definition: row['type'] == 'c' ? normalize_check_definition(row['definition']) : row['definition'],
              type: constraint_type(row['type']),
              validated: row['validated'],
              columns: row['columns'] ? JSON.parse(row['columns']) : []
            }
          end
          result
        end

        # PostgreSQL reparses this outer array cast as a cast on each element.
        # Match only the complete deparsed CHECK and keep each quoted token intact.
        def normalize_check_definition(definition)
          match = VARCHAR_ARRAY_CHECK.match(definition)
          return definition unless match

          prefix, literals, suffix = match.captures
          elements = literals.scan(VARCHAR_LITERAL).map { |literal| "(#{literal})::text" }
          "#{prefix}ARRAY[#{elements.join(', ')}]#{suffix}"
        end

        # Convert PostgreSQL constraint type code to symbol
        #
        # @param type_code [String] PostgreSQL constraint type code
        # @return [Symbol] Constraint type (:primary_key, :unique, :check, :exclusion, :unknown)
        def constraint_type(type_code)
          case type_code
          when 'p' then :primary_key
          when 'u' then :unique
          when 'c' then :check
          when 'x' then :exclusion
          else :unknown
          end
        end
      end
    end
  end
end
