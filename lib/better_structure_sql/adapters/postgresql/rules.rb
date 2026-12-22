# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Rewrite rules other than the ones that implement views
      module Rules
        # Fetch the INSERT, UPDATE and DELETE rules of tables, partitions and views
        #
        # The only SELECT rule is _RETURN, which is the view itself. Rules of a relation owned by an
        # extension are skipped, because the catalog does not tell them from the ones its script
        # creates (PostGIS puts three on geometry_columns).
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of rule hashes with :schema, :table, :name, :definition, :enabled, :comment
        def fetch_rules(connection)
          query = <<~SQL.squish
            SELECT
              n.nspname AS schema_name,
              c.relname AS table_name,
              r.rulename AS name,
              pg_get_ruledef(r.oid) AS definition,
              r.ev_enabled AS enabled,
              d.description AS comment
            FROM pg_rewrite r
            JOIN pg_class c ON c.oid = r.ev_class
            JOIN pg_namespace n ON n.oid = c.relnamespace
            LEFT JOIN pg_description d ON d.objoid = r.oid AND d.classoid = 'pg_rewrite'::regclass
            WHERE n.nspname = '#{DUMPED_SCHEMA}'
              AND r.ev_type <> '1'
              AND #{not_extension_member('c.oid')}
            ORDER BY c.relname, r.rulename
          SQL

          connection.select_all(query).map do |row|
            {
              schema: row['schema_name'],
              table: row['table_name'],
              name: row['name'],
              definition: stable_sql(row['definition']),
              enabled: row['enabled'],
              comment: row['comment']
            }
          end
        end
      end
    end
  end
end
