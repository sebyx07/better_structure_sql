# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Views and materialized views
      module Views
        # Fetch all views from the database, ordered so dependencies come first
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of view hashes with :schema, :name, :definition, :options
        def fetch_views(connection)
          rows = connection.select_all(relations_query('v')).map do |row|
            {
              schema: row['schema_name'],
              name: row['name'],
              definition: row['definition'],
              options: row['options']
            }
          end
          order_by_dependencies(rows, fetch_relation_dependencies(connection, 'v'))
        end

        # Fetch all materialized views from the database, ordered so dependencies come first
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of materialized view hashes with :schema, :name, :definition, :indexes, :comment
        def fetch_materialized_views(connection)
          indexes = fetch_materialized_view_indexes(connection)
          comments = fetch_relation_comments(connection, %w[m])
          rows = connection.select_all(relations_query('m')).map do |row|
            {
              schema: row['schema_name'],
              name: row['name'],
              definition: row['definition'],
              indexes: indexes[row['name']],
              comment: comments[row['name']]
            }
          end
          order_by_dependencies(rows, fetch_relation_dependencies(connection, 'm'))
        end

        private

        # SQL query for views or materialized views
        #
        # @param relkind [String] 'v' for views, 'm' for materialized views
        # @return [String] SQL query string
        def relations_query(relkind)
          <<~SQL.squish
            SELECT
              n.nspname AS schema_name,
              c.relname AS name,
              pg_get_viewdef(c.oid) AS definition,
              array_to_string(c.reloptions, ', ') AS options
            FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE c.relkind = '#{relkind}'
              AND n.nspname = '#{DUMPED_SCHEMA}'
              AND #{not_extension_member('c.oid')}
            ORDER BY c.relname
          SQL
        end

        # Fetch which views (or materialized views) reference each other
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param relkind [String] 'v' for views, 'm' for materialized views
        # @return [Hash<String, Array<String>>] Hash of relation name => names it depends on
        def fetch_relation_dependencies(connection, relkind)
          query = <<~SQL.squish
            SELECT DISTINCT dependent.relname AS name, referenced.relname AS depends_on
            FROM pg_depend d
            JOIN pg_rewrite r ON r.oid = d.objid
            JOIN pg_class dependent ON dependent.oid = r.ev_class
            JOIN pg_class referenced ON referenced.oid = d.refobjid
            JOIN pg_namespace n ON n.oid = dependent.relnamespace
            WHERE d.classid = 'pg_rewrite'::regclass
              AND d.refclassid = 'pg_class'::regclass
              AND dependent.oid <> referenced.oid
              AND dependent.relkind = '#{relkind}'
              AND referenced.relkind = '#{relkind}'
              AND n.nspname = '#{DUMPED_SCHEMA}'
            ORDER BY 1, 2
          SQL

          connection.select_all(query).each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |row, deps|
            deps[row['name']] << row['depends_on']
          end
        end

        # Fetch indexes for all materialized views
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Hash<String, Array<String>>] Hash of materialized view name => index definitions
        def fetch_materialized_view_indexes(connection)
          query = <<~SQL.squish
            SELECT t.relname AS matview_name, pg_get_indexdef(i.indexrelid) AS indexdef
            FROM pg_index i
            JOIN pg_class ic ON ic.oid = i.indexrelid
            JOIN pg_class t ON t.oid = i.indrelid
            JOIN pg_namespace n ON n.oid = t.relnamespace
            WHERE t.relkind = 'm'
              AND n.nspname = '#{DUMPED_SCHEMA}'
            ORDER BY t.relname, ic.relname
          SQL

          connection.select_all(query).each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |row, indexes|
            indexes[row['matview_name']] << row['indexdef']
          end
        end
      end
    end
  end
end
