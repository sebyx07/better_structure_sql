# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Extended statistics
      module Statistics
        # Start of pg_get_statisticsobjdef, up to the columns
        CREATE_STATISTICS = /\ACREATE STATISTICS (?:"(?:[^"]|"")+"|[^".]+)\.(?:"(?:[^"]|"")+"|[^" ]+)(?: \([a-z, ]+\))? ON /

        private_constant :CREATE_STATISTICS

        # Fetch the extended statistics of tables
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of statistics hashes with :table, :name, :definition, :target, :comment
        def fetch_statistics(connection)
          fetch_statistics_on(connection, %w[r p])
        end

        private

        # Fetch the extended statistics of relations of the given kinds
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param relkinds [Array<String>] pg_class relkind codes
        # @return [Array<Hash>] As {#fetch_statistics}
        def fetch_statistics_on(connection, relkinds)
          query = <<~SQL.squish
            SELECT
              t.relname AS table_name,
              s.stxname AS name,
              pg_get_statisticsobjdef(s.oid) AS definition,
              to_json(pg_get_statisticsobjdef_expressions(s.oid)) AS expressions,
              child.inhrelid IS NOT NULL AS inheritance_child,
              (
                SELECT json_agg(quote_ident(a.attname) ORDER BY CASE WHEN child.inhrelid IS NOT NULL THEN a.attname END, a.attnum)
                FROM pg_attribute a
                WHERE a.attrelid = t.oid AND a.attnum = ANY (s.stxkeys)
              ) AS columns,
              t.oid::regclass::text AS relation,
              CASE WHEN s.stxstattarget >= 0 THEN s.stxstattarget END AS target,
              obj_description(s.oid, 'pg_statistic_ext') AS comment
            FROM pg_statistic_ext s
            JOIN pg_class t ON t.oid = s.stxrelid
            LEFT JOIN (SELECT DISTINCT inhrelid FROM pg_inherits) child ON child.inhrelid = t.oid AND NOT t.relispartition
            WHERE s.stxnamespace = '#{DUMPED_SCHEMA}'::regnamespace
              AND t.relnamespace = '#{DUMPED_SCHEMA}'::regnamespace
              AND t.relkind IN (#{relkinds.map { |kind| "'#{kind}'" }.join(', ')})
              AND #{not_extension_member('t.oid')}
            ORDER BY t.relname, s.stxname
          SQL

          connection.select_all(query).map do |row|
            {
              table: row['table_name'],
              name: row['name'],
              definition: statistics_definition(row),
              target: row['target'],
              comment: row['comment']
            }
          end
        end

        # pg_get_statisticsobjdef leaves out parentheses that stable_sql needs to recognize a spelling,
        # so expressions are taken from the function that prints them alone, with all parentheses.
        # It lists columns in table order, which a reload can change for an inheritance child: there they are by name.
        def statistics_definition(row)
          return row['definition'] unless row['expressions'] || row['inheritance_child']

          expressions = JSON.parse(row['expressions'] || '[]').map { |expression| "(#{stable_sql(expression)})" }
          "#{row['definition'][CREATE_STATISTICS]}#{[*JSON.parse(row['columns'] || '[]'), *expressions].join(', ')} FROM #{row['relation']}"
        end
      end
    end
  end
end
