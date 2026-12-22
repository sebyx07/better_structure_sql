# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Views and materialized views
      module Views
        # Fetch all views from the database, by name
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of view hashes with :schema, :name, :definition, :options and,
        #   for a view whose columns have defaults, :column_defaults (:column, :default)
        def fetch_views(connection)
          query = <<~SQL.squish
            SELECT
              n.nspname AS schema_name,
              c.relname AS name,
              pg_get_viewdef(c.oid) AS definition,
              array_to_string(c.reloptions, ', ') AS options,
              defaults.columns AS column_defaults
            #{relations_of_kind('v', <<~JOINS)}
              LEFT JOIN (
                SELECT ad.adrelid,
                  json_agg(json_build_object('column', a.attname, 'default', pg_get_expr(ad.adbin, ad.adrelid)) ORDER BY a.attnum) AS columns
                FROM pg_attrdef ad
                JOIN pg_class v ON v.oid = ad.adrelid AND v.relkind = 'v'
                JOIN pg_attribute a ON a.attrelid = ad.adrelid AND a.attnum = ad.adnum
                GROUP BY ad.adrelid
              ) defaults ON defaults.adrelid = c.oid
            JOINS
          SQL

          connection.select_all(query).map do |row|
            {
              schema: row['schema_name'],
              name: row['name'],
              definition: stable_sql(row['definition']),
              options: row['options'],
              column_defaults: parse_json(row['column_defaults'])&.map { |column| column.merge(default: stable_sql(column[:default])) }
            }.compact
          end
        end

        # Fetch all materialized views from the database, by name
        #
        # Whether a view has been populated is data, not structure: it changes with a REFRESH.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of materialized view hashes with :schema, :name, :definition, :indexes,
        #   :comment and, where they differ from the defaults, :access_method, :storage_parameters,
        #   :column_settings, :cluster_index and :statistics
        def fetch_materialized_views(connection)
          indexes = fetch_indexes_on(connection, %w[m]).group_by { |index| index[:table] }
          statistics = fetch_statistics_on(connection, %w[m]).group_by { |object| object[:table] }

          connection.select_all(materialized_views_query).map do |row|
            {
              schema: row['schema_name'],
              name: row['name'],
              access_method: row['access_method'],
              storage_parameters: row['storage_parameters'],
              definition: stable_sql(row['definition']),
              column_settings: parse_json(row['column_settings']),
              indexes: indexes.fetch(row['name'], []),
              cluster_index: indexes[row['name']]&.find { |index| index[:clustered] }&.fetch(:name),
              statistics: statistics[row['name']],
              comment: row['comment']
            }.compact
          end
        end

        private

        # FROM, WHERE and ORDER BY of a query on the views of the dumped schema
        #
        # @param relkind [String] 'v' for views, 'm' for materialized views
        # @param joins [String] More joins on pg_class c
        # @return [String] End of a SQL query
        def relations_of_kind(relkind, joins = '')
          <<~SQL
            FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            #{joins}
            WHERE c.relkind = '#{relkind}'
              AND n.nspname = '#{DUMPED_SCHEMA}'
              AND #{not_extension_member('c.oid')}
            ORDER BY c.relname
          SQL
        end

        # @return [String] SQL query string
        def materialized_views_query
          <<~SQL.squish
            SELECT
              n.nspname AS schema_name,
              c.relname AS name,
              pg_get_viewdef(c.oid) AS definition,
              obj_description(c.oid, 'pg_class') AS comment,
              NULLIF(am.amname, 'heap') AS access_method,
              NULLIF(concat_ws(', ', #{options_list('c.reloptions')}, #{options_list('toast.reloptions', prefix: 'toast.')}), '')
                AS storage_parameters,
              (
                SELECT json_agg(json_strip_nulls(json_build_object(
                  'column', s.attname, 'storage', s.storage, 'compression', s.compression, 'statistics', s.statistics, 'options', s.options
                )) ORDER BY s.attnum)
                FROM (
                  SELECT
                    a.attname, a.attnum,
                    CASE WHEN a.attstorage <> t.typstorage THEN #{storage_name('a.attstorage')} END AS storage,
                    CASE a.attcompression WHEN 'p' THEN 'pglz' WHEN 'l' THEN 'lz4' END AS compression,
                    NULLIF(a.attstattarget, -1) AS statistics,
                    #{options_list('a.attoptions', except: Columns::SERVER_STAMP_OPTION)} AS options
                  FROM pg_attribute a
                  JOIN pg_type t ON t.oid = a.atttypid
                  WHERE a.attrelid = c.oid AND a.attnum > 0
                ) s
                WHERE num_nonnulls(s.storage, s.compression, s.statistics, s.options) > 0
              ) AS column_settings
            #{relations_of_kind('m', <<~JOINS)}
              LEFT JOIN pg_am am ON am.oid = c.relam
              LEFT JOIN pg_class toast ON toast.oid = c.reltoastrelid
            JOINS
          SQL
        end

        # @param json [String, nil] Result of json_agg
        # @return [Array<Hash>, nil]
        def parse_json(json)
          json && JSON.parse(json, symbolize_names: true)
        end
      end
    end
  end
end
