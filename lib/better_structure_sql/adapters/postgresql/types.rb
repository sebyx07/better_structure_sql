# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Enums, composite types, ranges and domains
      module Types
        # Fetch all custom types (enums, composite types, domains, ranges) from the database
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of type hashes with :name, :schema, :type, and type-specific attributes
        def fetch_custom_types(connection)
          connection.select_all(custom_types_query).map { |row| build_custom_type(connection, row) }
        end

        private

        # Convert PostgreSQL type code to category string
        #
        # @param type_code [String] PostgreSQL type code ('e' = enum, 'c' = composite, 'd' = domain, 'r' = range)
        # @return [String] Type category ('enum', 'composite', 'domain', 'range', 'unknown')
        def type_category(type_code)
          case type_code
          when 'e' then 'enum'
          when 'c' then 'composite'
          when 'd' then 'domain'
          when 'r' then 'range'
          else 'unknown'
          end
        end

        # SQL query for fetching custom types
        #
        # Composite types backing tables, views and other relations are skipped,
        # as are types owned by extensions.
        #
        # @return [String] SQL query string
        def custom_types_query
          <<~SQL.squish
            SELECT
              t.oid,
              t.typname as name,
              t.typtype as type,
              n.nspname as schema
            FROM pg_type t
            JOIN pg_namespace n ON n.oid = t.typnamespace
            LEFT JOIN pg_class c ON c.oid = t.typrelid
            WHERE t.typtype IN ('e', 'c', 'd', 'r')
              AND n.nspname = '#{DUMPED_SCHEMA}'
              AND (t.typrelid = 0 OR c.relkind = 'c')
              AND NOT EXISTS (
                SELECT 1 FROM pg_depend d
                WHERE d.classid = 'pg_type'::regclass AND d.objid = t.oid AND d.deptype = 'e'
              )
            ORDER BY t.typname
          SQL
        end

        # Build custom type hash from query row
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param row [Hash] Row from custom_types_query
        # @return [Hash] Type hash with name, schema, type, and type-specific attributes
        def build_custom_type(connection, row)
          type_data = {
            name: row['name'],
            schema: row['schema'],
            type: type_category(row['type'])
          }

          case row['type']
          when 'e'
            type_data[:values] = fetch_enum_values(connection, row['oid'])
          when 'c'
            type_data[:attributes] = fetch_composite_attributes(connection, row['oid'])
          when 'd'
            type_data.merge!(fetch_domain_details(connection, row['oid']))
          when 'r'
            type_data.merge!(fetch_range_details(connection, row['oid']))
          end

          type_data
        end

        # Fetch enum values for an enum type
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param type_oid [Integer] Enum type oid
        # @return [Array<String>] Array of enum values in sort order
        def fetch_enum_values(connection, type_oid)
          query = <<~SQL.squish
            SELECT enumlabel FROM pg_enum WHERE enumtypid = #{Integer(type_oid)} ORDER BY enumsortorder
          SQL

          connection.select_all(query).pluck('enumlabel')
        end

        # Fetch attributes for a composite type
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param type_oid [Integer] Composite type oid
        # @return [Array<Hash>] Array of attribute hashes with :name, :type
        def fetch_composite_attributes(connection, type_oid)
          query = <<~SQL.squish
            SELECT a.attname AS name, format_type(a.atttypid, a.atttypmod) AS type
            FROM pg_attribute a
            JOIN pg_type t ON t.typrelid = a.attrelid
            WHERE t.oid = #{Integer(type_oid)}
              AND a.attnum > 0
              AND NOT a.attisdropped
            ORDER BY a.attnum
          SQL

          connection.select_all(query).map do |row|
            { name: row['name'], type: row['type'] }
          end
        end

        # Fetch details for a domain type
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param type_oid [Integer] Domain type oid
        # @return [Hash] Domain details with :base_type, :default, :not_null, :constraints
        def fetch_domain_details(connection, type_oid)
          query = <<~SQL.squish
            SELECT
              format_type(t.typbasetype, t.typtypmod) AS base_type,
              t.typdefault AS default_value,
              t.typnotnull AS not_null
            FROM pg_type t
            WHERE t.oid = #{Integer(type_oid)}
          SQL

          row = connection.select_all(query).first
          {
            base_type: row['base_type'],
            default: row['default_value'],
            not_null: row['not_null'],
            constraints: fetch_domain_constraints(connection, type_oid)
          }
        end

        # Fetch CHECK constraints of a domain
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param type_oid [Integer] Domain type oid
        # @return [Array<Hash>] Array of constraint hashes with :name, :definition
        def fetch_domain_constraints(connection, type_oid)
          query = <<~SQL.squish
            SELECT conname AS name, pg_get_constraintdef(oid) AS definition
            FROM pg_constraint
            WHERE contypid = #{Integer(type_oid)} AND contype = 'c'
            ORDER BY conname
          SQL

          connection.select_all(query).map do |row|
            { name: row['name'], definition: row['definition'] }
          end
        end

        # Fetch details for a range type
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param type_oid [Integer] Range type oid
        # @return [Hash] Range details with :subtype, :subtype_opclass, :collation, :canonical, :subtype_diff
        def fetch_range_details(connection, type_oid)
          query = <<~SQL.squish
            SELECT
              format_type(r.rngsubtype, NULL) AS subtype,
              CASE WHEN NOT opc.opcdefault THEN quote_ident(opc.opcname) END AS subtype_opclass,
              CASE WHEN r.rngcollation <> st.typcollation THEN quote_ident(co.collname) END AS collation,
              NULLIF(r.rngcanonical, 0)::regproc::text AS canonical,
              NULLIF(r.rngsubdiff, 0)::regproc::text AS subtype_diff
            FROM pg_range r
            JOIN pg_type st ON st.oid = r.rngsubtype
            JOIN pg_opclass opc ON opc.oid = r.rngsubopc
            LEFT JOIN pg_collation co ON co.oid = r.rngcollation
            WHERE r.rngtypid = #{Integer(type_oid)}
          SQL

          connection.select_all(query).first.symbolize_keys
        end
      end
    end
  end
end
