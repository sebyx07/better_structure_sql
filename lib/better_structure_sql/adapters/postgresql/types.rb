# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Enums, composite types, ranges and domains
      module Types
        # pg_type.typtype => category. Base types need C functions: the doctor reports them.
        TYPE_CATEGORIES = { 'e' => 'enum', 'c' => 'composite', 'd' => 'domain', 'r' => 'range' }.freeze

        # Fetch all custom types from the database
        #
        # Runs one query for the types and at most five for their details, however many types there are.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of type hashes with :name, :schema, :type (a TYPE_CATEGORIES value)
        #   and type-specific attributes
        def fetch_custom_types(connection)
          rows = connection.select_all(custom_types_query).to_a
          details = rows.group_by { |row| row['type'] }.map do |type, of_type|
            fetch_type_details(connection, type, of_type.pluck('oid'))
          end.reduce({}, :merge)

          rows.map do |row|
            { name: row['name'], schema: row['schema'], type: TYPE_CATEGORIES.fetch(row['type']), **details.fetch(row['oid']) }
          end
        end

        private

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
            WHERE t.typtype IN (#{TYPE_CATEGORIES.keys.map { |type| "'#{type}'" }.join(', ')})
              AND n.nspname = '#{DUMPED_SCHEMA}'
              AND (t.typrelid = 0 OR c.relkind = 'c')
              AND NOT EXISTS (
                SELECT 1 FROM pg_depend d
                WHERE d.classid = 'pg_type'::regclass AND d.objid = t.oid AND d.deptype = 'e'
              )
            ORDER BY t.typname
          SQL
        end

        # Fetch the attributes specific to one kind of type
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param type [String] pg_type.typtype shared by the types
        # @param oids [Array<Integer>] Type oids
        # @return [Hash<Integer, Hash>] Hash of type oid => type-specific attributes
        def fetch_type_details(connection, type, oids)
          case type
          when 'e' then fetch_enum_details(connection, oids)
          when 'c' then fetch_composite_details(connection, oids)
          when 'd' then fetch_domain_details(connection, oids)
          when 'r' then fetch_range_details(connection, oids)
          end
        end

        # Fetch enum labels in sort order
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param oids [Array<Integer>] Enum type oids
        # @return [Hash<Integer, Hash>] Hash of type oid => :values
        def fetch_enum_details(connection, oids)
          query = <<~SQL.squish
            SELECT enumtypid, enumlabel FROM pg_enum
            WHERE enumtypid IN (#{oid_list(oids)})
            ORDER BY enumtypid, enumsortorder
          SQL

          labels = connection.select_all(query).group_by { |row| row['enumtypid'] }
          oids.index_with { |oid| { values: labels.fetch(oid, []).pluck('enumlabel') } }
        end

        # Fetch composite type attributes in declaration order
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param oids [Array<Integer>] Composite type oids
        # @return [Hash<Integer, Hash>] Hash of type oid => :attributes, hashes with :name, :type and :collation
        #   (nil when it is the default of the attribute's type)
        def fetch_composite_details(connection, oids)
          query = <<~SQL.squish
            SELECT
              t.oid,
              a.attname AS name,
              format_type(a.atttypid, a.atttypmod) AS type,
              CASE WHEN a.attcollation <> at.typcollation THEN a.attcollation::regcollation::text END AS collation
            FROM pg_type t
            JOIN pg_attribute a ON a.attrelid = t.typrelid AND a.attnum > 0 AND NOT a.attisdropped
            JOIN pg_type at ON at.oid = a.atttypid
            WHERE t.oid IN (#{oid_list(oids)})
            ORDER BY t.oid, a.attnum
          SQL

          attributes = connection.select_all(query).group_by { |row| row['oid'] }
          oids.index_with do |oid|
            { attributes: attributes.fetch(oid, []).map { |row| row.except('oid').symbolize_keys } }
          end
        end

        # Fetch domain definitions
        #
        # The default is deparsed from the stored expression: pg_type.typdefault keeps the text it
        # had when the domain was created, with the names of since renamed functions.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param oids [Array<Integer>] Domain type oids
        # @return [Hash<Integer, Hash>] Hash of type oid => :base_type, :collation (nil when it is the
        #   base type's), :default, :copies_default (true when only the base type has a default, which
        #   CREATE DOMAIN copies), :not_null, :not_null_constraint and :constraints
        def fetch_domain_details(connection, oids)
          query = <<~SQL.squish
            SELECT
              t.oid,
              format_type(t.typbasetype, t.typtypmod) AS base_type,
              CASE WHEN t.typcollation <> base.typcollation THEN t.typcollation::regcollation::text END AS collation,
              pg_get_expr(t.typdefaultbin, 0) AS "default",
              t.typdefaultbin IS NULL AND base.typdefaultbin IS NOT NULL AS copies_default,
              t.typnotnull AS not_null
            FROM pg_type t
            JOIN pg_type base ON base.oid = t.typbasetype
            WHERE t.oid IN (#{oid_list(oids)})
            ORDER BY t.oid
          SQL

          constraints = fetch_domain_constraints(connection, oids)
          connection.select_all(query).to_h do |row|
            checks, not_nulls = constraints.fetch(row['oid'], []).partition { |constraint| constraint['type'] == 'c' }
            domain = row.except('oid').symbolize_keys
            domain[:default] = stable_sql(domain[:default])
            domain.delete(:copies_default) unless domain[:copies_default]
            domain[:not_null_constraint] = not_nulls.first&.fetch('name')
            domain[:constraints] = checks.map do |check|
              { name: check['name'], definition: stable_sql(check['definition']), validated: check['validated'] }
            end
            [row['oid'], domain]
          end
        end

        # Fetch the CHECK constraints of domains, and the NOT NULL constraints whose name was
        # chosen by the user (PostgreSQL 17+ stores them; the default is <domain>_not_null, cut to 63 bytes)
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param oids [Array<Integer>] Domain type oids
        # @return [Hash<Integer, Array<Hash>>] Hash of type oid => constraint rows
        def fetch_domain_constraints(connection, oids)
          query = <<~SQL.squish
            SELECT
              con.contypid,
              con.conname AS name,
              con.contype AS type,
              pg_get_constraintdef(con.oid) AS definition,
              con.convalidated AS validated
            FROM pg_constraint con
            JOIN pg_type t ON t.oid = con.contypid
            WHERE con.contypid IN (#{oid_list(oids)})
              AND (con.contype = 'c' OR con.contype = 'n' AND con.conname <> (left(t.typname, 54) || '_not_null'))
            ORDER BY con.contypid, con.conname
          SQL

          connection.select_all(query).group_by { |row| row['contypid'] }
        end

        # Fetch range definitions
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param oids [Array<Integer>] Range type oids
        # @return [Hash<Integer, Hash>] Hash of type oid => :subtype, and what differs from the
        #   defaults of the subtype: :subtype_opclass, :collation, :canonical, :subtype_diff, :multirange_type_name
        def fetch_range_details(connection, oids)
          query = <<~SQL.squish
            SELECT
              t.oid,
              format_type(r.rngsubtype, NULL) AS subtype,
              CASE WHEN opc.opcdefault THEN NULL
                   WHEN pg_opclass_is_visible(opc.oid) THEN quote_ident(opc.opcname)
                   ELSE format('%I.%I', opcn.nspname, opc.opcname) END AS subtype_opclass,
              CASE WHEN r.rngcollation <> st.typcollation THEN r.rngcollation::regcollation::text END AS collation,
              NULLIF(r.rngcanonical, 0)::regproc::text AS canonical,
              NULLIF(r.rngsubdiff, 0)::regproc::text AS subtype_diff,
              CASE WHEN mt.typnamespace <> t.typnamespace THEN format('%I.%I', mtn.nspname, mt.typname)
                   WHEN mt.typname <> #{default_multirange_name('t.typname')} THEN format_type(mt.oid, NULL) END AS multirange_type_name
            FROM pg_range r
            JOIN pg_type t ON t.oid = r.rngtypid
            JOIN pg_type st ON st.oid = r.rngsubtype
            JOIN pg_type mt ON mt.oid = r.rngmultitypid
            JOIN pg_namespace mtn ON mtn.oid = mt.typnamespace
            JOIN pg_opclass opc ON opc.oid = r.rngsubopc
            JOIN pg_namespace opcn ON opcn.oid = opc.opcnamespace
            WHERE r.rngtypid IN (#{oid_list(oids)})
            ORDER BY t.oid
          SQL

          connection.select_all(query).to_h { |row| [row['oid'], row.except('oid').symbolize_keys] }
        end

        # SQL computing the multirange name PostgreSQL picks for a range (makeMultirangeTypeName)
        #
        # @param range_name [String] Column holding the range's name
        # @return [String] SQL expression of type name, which cuts it to 63 bytes
        def default_multirange_name(range_name)
          <<~SQL.squish
            (CASE WHEN #{range_name} LIKE '%range%' THEN regexp_replace(#{range_name}, 'range', 'multirange')
                  ELSE left(#{range_name}, 52) || '_multirange' END)::name
          SQL
        end
      end
    end
  end
end
