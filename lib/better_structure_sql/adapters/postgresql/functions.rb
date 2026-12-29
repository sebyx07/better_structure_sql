# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Functions, procedures and aggregates
      module Functions
        # Fetch all functions, procedures and aggregates from the database
        #
        # Skips extension members and functions created implicitly by a type
        # (e.g. range type constructors).
        #
        # pg_get_functiondef refuses aggregates, so an aggregate has no :definition but an
        # :aggregate hash: its :signature and the CREATE AGGREGATE options that differ from the default.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of function hashes with :schema, :name, :definition, :arguments, :return_type, :language, :volatility, :strict, :security_definer, :aggregate
        def fetch_functions(connection)
          options = aggregate_options
          query = <<~SQL.squish
            WITH dumped_aggregate AS MATERIALIZED (
              SELECT a.*, n.nspname, p.proname, p.proparallel, p.prosupport
              FROM pg_aggregate a
              JOIN pg_proc p ON p.oid = a.aggfnoid
              JOIN pg_namespace n ON n.oid = p.pronamespace
              WHERE n.nspname = '#{DUMPED_SCHEMA}'
            ), aggregate AS (
              SELECT a.aggfnoid::oid as aggregate_oid, #{options.map { |name, expression| "#{expression} as #{name}" }.join(', ')}
              FROM dumped_aggregate a
            )
            SELECT
              n.nspname as schema,
              p.proname as name,
              CASE WHEN p.prokind <> 'a' THEN pg_get_functiondef(p.oid) END as definition,
              pg_get_function_identity_arguments(p.oid) as arguments,
              pg_get_function_result(p.oid) as return_type,
              l.lanname as language,
              p.provolatile as volatility,
              p.proisstrict as strict,
              p.prosecdef as security_definer,
              a.*
            FROM pg_proc p
            JOIN pg_namespace n ON n.oid = p.pronamespace
            JOIN pg_language l ON l.oid = p.prolang
            LEFT JOIN aggregate a ON a.aggregate_oid = p.oid
            WHERE n.nspname = '#{DUMPED_SCHEMA}'
              AND NOT EXISTS (
                SELECT 1 FROM pg_depend d
                WHERE d.classid = 'pg_proc'::regclass AND d.objid = p.oid AND d.deptype IN ('e', 'i')
              )
            ORDER BY n.nspname, p.proname, pg_get_function_identity_arguments(p.oid) COLLATE "C"
          SQL

          connection.select_all(query).map do |row|
            {
              schema: row['schema'],
              name: row['name'],
              definition: stable_sql(row['definition']),
              arguments: row['arguments'],
              return_type: row['return_type'],
              language: row['language'],
              volatility: volatility_code(row['volatility']),
              strict: row['strict'],
              security_definer: row['security_definer'],
              aggregate: (options.keys.index_with { |name| row[name.to_s] }.compact if row['aggregate_oid'])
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

        # What CREATE AGGREGATE needs, as SQL expressions that are NULL for an absent or default option
        #
        # They look up names, so they only run on the aggregates of the dumped schema: over the whole
        # catalog the planner expects enough work to JIT-compile the query, which made it 4 times slower.
        #
        # @return [Hash<Symbol, String>] Option name => SQL expression
        def aggregate_options
          {
            signature: "format('%I.%I(%s)', a.nspname, a.proname, COALESCE(NULLIF(pg_get_function_identity_arguments(a.aggfnoid), ''), '*'))",
            sfunc: support_function('a.aggtransfn'),
            stype: 'format_type(a.aggtranstype, NULL)',
            sspace: 'NULLIF(a.aggtransspace, 0)',
            finalfunc: support_function('a.aggfinalfn'),
            finalfunc_extra: 'NULLIF(a.aggfinalextra, false)',
            finalfunc_modify: final_function_modify('a.aggfinalmodify'),
            combinefunc: support_function('a.aggcombinefn'),
            serialfunc: support_function('a.aggserialfn'),
            deserialfunc: support_function('a.aggdeserialfn'),
            initcond: 'a.agginitval',
            msfunc: support_function('a.aggmtransfn'),
            minvfunc: support_function('a.aggminvtransfn'),
            mstype: 'format_type(NULLIF(a.aggmtranstype, 0), NULL)',
            msspace: 'NULLIF(a.aggmtransspace, 0)',
            mfinalfunc: support_function('a.aggmfinalfn'),
            mfinalfunc_extra: 'NULLIF(a.aggmfinalextra, false)',
            mfinalfunc_modify: final_function_modify('a.aggmfinalmodify'),
            minitcond: 'a.aggminitval',
            sortop: <<~SQL.squish,
              (SELECT format('OPERATOR(%I.%s)', opn.nspname, op.oprname)
               FROM pg_operator op JOIN pg_namespace opn ON opn.oid = op.oprnamespace WHERE op.oid = a.aggsortop)
            SQL
            parallel: "CASE a.proparallel WHEN 's' THEN 'SAFE' WHEN 'r' THEN 'RESTRICTED' END",
            support: support_function('a.prosupport'), # PostgreSQL 19+
            hypothetical: "NULLIF(a.aggkind = 'h', false)"
          }
        end

        # Always schema-qualified, as in pg_get_functiondef: a regproc is qualified only while
        # its name is overloaded, so an unrelated new function could change the dump
        def support_function(oid_column)
          <<~SQL.squish
            (SELECT format('%I.%I', fnn.nspname, fn.proname)
             FROM pg_proc fn JOIN pg_namespace fnn ON fnn.oid = fn.pronamespace WHERE fn.oid = #{oid_column})
          SQL
        end

        # The default depends on the kind: READ_ONLY for a normal aggregate, READ_WRITE for an ordered-set one
        def final_function_modify(column)
          <<~SQL.squish
            CASE WHEN #{column} <> CASE a.aggkind WHEN 'n' THEN 'r' ELSE 'w' END
              THEN CASE #{column} WHEN 'r' THEN 'READ_ONLY' WHEN 's' THEN 'SHAREABLE' ELSE 'READ_WRITE' END END
          SQL
        end
      end
    end
  end
end
