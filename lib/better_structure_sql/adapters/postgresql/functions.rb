# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Functions and procedures
      module Functions
        # Fetch all functions and procedures from the database
        #
        # Skips extension members and functions created implicitly by a type
        # (e.g. range type constructors).
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of function hashes with :schema, :name, :definition, :arguments, :return_type, :language, :volatility, :strict, :security_definer
        def fetch_functions(connection)
          query = <<~SQL.squish
            SELECT
              n.nspname as schema,
              p.proname as name,
              pg_get_functiondef(p.oid) as definition,
              pg_get_function_identity_arguments(p.oid) as arguments,
              pg_get_function_result(p.oid) as return_type,
              l.lanname as language,
              p.provolatile as volatility,
              p.proisstrict as strict,
              p.prosecdef as security_definer
            FROM pg_proc p
            JOIN pg_namespace n ON n.oid = p.pronamespace
            JOIN pg_language l ON l.oid = p.prolang
            WHERE n.nspname = '#{DUMPED_SCHEMA}'
              AND p.prokind IN ('f', 'p', 'w')
              AND NOT EXISTS (
                SELECT 1 FROM pg_depend d
                WHERE d.classid = 'pg_proc'::regclass AND d.objid = p.oid AND d.deptype IN ('e', 'i')
              )
            ORDER BY n.nspname, p.proname, pg_get_function_identity_arguments(p.oid)
          SQL

          connection.select_all(query).map do |row|
            {
              schema: row['schema'],
              name: row['name'],
              definition: row['definition'],
              arguments: row['arguments'],
              return_type: row['return_type'],
              language: row['language'],
              volatility: volatility_code(row['volatility']),
              strict: row['strict'],
              security_definer: row['security_definer']
            }
          end
        end

        private

        # Convert PostgreSQL volatility code to string
        #
        # @param code [String] PostgreSQL volatility code ('i' = immutable, 's' = stable, 'v' = volatile)
        # @return [String] Volatility string ('IMMUTABLE', 'STABLE', 'VOLATILE')
        def volatility_code(code)
          case code
          when 'i' then 'IMMUTABLE'
          when 's' then 'STABLE'
          when 'v' then 'VOLATILE'
          else 'VOLATILE'
          end
        end
      end
    end
  end
end
