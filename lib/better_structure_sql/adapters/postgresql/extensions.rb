# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Extensions installed outside the system schemas
      module Extensions
        # Fetch all extensions from the database
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of extension hashes with :name, :version, :schema
        def fetch_extensions(connection)
          query = <<~SQL.squish
            SELECT extname, extversion, nspname as schema_name
            FROM pg_extension
            JOIN pg_namespace ON pg_namespace.oid = pg_extension.extnamespace
            WHERE nspname NOT IN ('pg_catalog', 'information_schema')
            ORDER BY extname
          SQL

          connection.execute(query).map do |row|
            {
              name: row['extname'],
              version: row['extversion'],
              schema: row['schema_name']
            }
          end
        end
      end
    end
  end
end
