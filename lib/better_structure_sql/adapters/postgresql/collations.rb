# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Collations created in the dumped schema
      module Collations
        COLLATION_PROVIDERS = { 'b' => 'builtin', 'c' => 'libc', 'i' => 'icu' }.freeze

        # Fetch collations, except those owned by an extension
        #
        # Every server version keeps the locale in other columns (collcollate and collctype,
        # colliculocale since 15, colllocale since 17; collicurules since 16), so they are read
        # from the row as JSON, where a missing column is NULL. collversion, the version of the
        # library that provides the collation, belongs to the server and is left out.
        #
        # pg_import_system_collations also adds the locales of other encodings. No statement can use them in
        # this database, and CREATE COLLATION refuses them.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of collation hashes with :name, :schema, :provider, :deterministic,
        #   :locale (or :lc_collate and :lc_ctype when they differ), :rules and :comment
        def fetch_collations(connection)
          query = <<~SQL.squish
            SELECT
              c.collname AS name,
              n.nspname AS schema,
              c.collprovider AS provider,
              c.collisdeterministic AS deterministic,
              COALESCE(j.attributes ->> 'colllocale', j.attributes ->> 'colliculocale',
                       CASE WHEN c.collcollate = c.collctype THEN c.collcollate END) AS locale,
              c.collcollate AS lc_collate,
              c.collctype AS lc_ctype,
              j.attributes ->> 'collicurules' AS rules,
              obj_description(c.oid, 'pg_collation') AS comment
            FROM pg_collation c
            JOIN pg_namespace n ON n.oid = c.collnamespace
            CROSS JOIN LATERAL (SELECT to_jsonb(c) AS attributes) j
            WHERE n.nspname = '#{DUMPED_SCHEMA}'
              AND c.collencoding IN (-1, pg_char_to_encoding(getdatabaseencoding()))
              AND NOT EXISTS (
                SELECT 1 FROM pg_depend d
                WHERE d.classid = 'pg_collation'::regclass AND d.objid = c.oid AND d.deptype = 'e'
              )
            ORDER BY c.collname
          SQL

          connection.select_all(query).map do |row|
            row.symbolize_keys.merge(provider: COLLATION_PROVIDERS.fetch(row['provider']))
          end
        end
      end
    end
  end
end
