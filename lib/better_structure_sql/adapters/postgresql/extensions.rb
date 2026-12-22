# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Installed extensions
      module Extensions
        # Fetch all extensions from the database
        #
        # Ordered by name, except that an extension follows the ones it requires. Only
        # plpgsql is left out: every new database has it. Other extensions in pg_catalog
        # (procedural languages, pg_cron) have to be created like any other.
        #
        # Comments are left out: CREATE EXTENSION sets the default one, and an upgraded extension
        # keeps that of its old release, which looks the same as a comment of the user.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of extension hashes with :name, :quoted_name (quoted only where SQL needs
        #   it), :version, :schema, and :level (see {DependencyResolver#levels}) when it requires others
        def fetch_extensions(connection)
          query = <<~SQL.squish
            SELECT
              e.extname,
              quote_ident(e.extname) AS quoted_name,
              e.extversion,
              n.nspname AS schema_name,
              (
                SELECT json_agg(required.extname ORDER BY required.extname)
                FROM pg_depend d
                JOIN pg_extension required ON required.oid = d.refobjid
                WHERE d.classid = 'pg_extension'::regclass AND d.objid = e.oid
                  AND d.refclassid = 'pg_extension'::regclass
              ) AS requires
            FROM pg_extension e
            JOIN pg_namespace n ON n.oid = e.extnamespace
            WHERE e.extname <> 'plpgsql'
            ORDER BY e.extname
          SQL

          rows = connection.execute(query).to_a
          resolver = DependencyResolver.new
          rows.each { |row| resolver.add_object(row['extname'], depends_on: JSON.parse(row['requires'] || '[]')) }
          by_name = rows.index_by { |row| row['extname'] }
          resolver.levels.map { |name, level| build_extension(by_name.fetch(name), level) }
        end

        private

        # Whether an extension lives in a schema named like the current role
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Boolean]
        def extension_in_role_schema?(connection)
          connection.select_value(<<~SQL.squish)
            SELECT EXISTS (
              SELECT 1 FROM pg_extension e JOIN pg_namespace n ON n.oid = e.extnamespace WHERE n.nspname = current_user
            )
          SQL
        end

        # @param row [Hash] Row from fetch_extensions
        # @param level [Integer] Longest chain of extensions it requires
        # @return [Hash] Extension metadata
        def build_extension(row, level)
          extension = { name: row['extname'], quoted_name: row['quoted_name'], version: row['extversion'], schema: row['schema_name'] }
          level.zero? ? extension : extension.merge(level:)
        end
      end
    end
  end
end
