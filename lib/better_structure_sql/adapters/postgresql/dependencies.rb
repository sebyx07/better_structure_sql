# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # What each object needs to exist before it can be created, from pg_depend
      module Dependencies
        # Names every object of the dumped schema once, then joins pg_depend on both sides.
        #
        # object:    what can be needed. Arrays, multiranges and range constructors count as their
        #            type, row types as their relation, partitions as their root table (it brings them).
        #            Every relation has a row type, so only those something needs are looked at.
        # dependent: what needs something, by the statement that creates it:
        #   - views: their query (rule _RETURN; other rules are created later) and column defaults
        #   - materialized views: their query, the indexes and the statistics written with them
        #   - tables: column types, parents, functions of the partition key, of generated columns
        #     and of exclusion constraints
        #   - table defaults and checks: nodes of their own ("default:table.column",
        #     "check:table.constraint") that the table needs, because they can also be added later.
        #     The columns of the table and the sequences they name are left out: both exist by then.
        #     Another relation is a constant, 't'::regclass, which is looked up when the table is created
        #     (PostgreSQL 14 records the functions of a generated column as automatic dependencies)
        #   - table indexes ("index:name") and extended statistics ("statistics:name")
        #   - routines (signature, BEGIN ATOMIC body), custom types (attributes, base type, subtype,
        #     support functions, domain defaults and checks), collations and text search objects.
        #     A thesaurus names a dictionary in its options, which pg_depend does not record: it
        #     needs every dictionary that is not a thesaurus
        DEPENDENCIES_SQL = <<~SQL.freeze
          WITH needed_type AS (
            SELECT DISTINCT refobjid AS oid FROM pg_depend WHERE refclassid = 'pg_type'::regclass AND deptype = 'n'
          ), relation AS (
            SELECT c.oid, c.reltype, c.relkind, COALESCE(root.relname, c.relname) AS name,
                   '#{CreationOrder::RELATION_PREFIX}' || COALESCE(root.relname, c.relname) AS key
            FROM pg_class c
            LEFT JOIN pg_class root ON root.oid = CASE WHEN c.relispartition THEN pg_partition_root(c.oid) END
            WHERE c.relnamespace = %<schema>s::regnamespace AND c.relkind IN ('r', 'p', 'f', 'v', 'm', 'S')
          ), type AS (
            SELECT t.oid, t.typarray, t.typrelid, r.rngmultitypid,
                   COALESCE(relation.key, '#{CreationOrder::TYPE_PREFIX}' || t.typname) AS key
            FROM pg_type t
            LEFT JOIN relation ON relation.reltype = t.oid
            LEFT JOIN pg_range r ON r.rngtypid = t.oid
            WHERE t.typnamespace = %<schema>s::regnamespace AND t.typtype IN ('e', 'c', 'd', 'r')
              AND (relation.oid IS NULL OR t.oid IN (SELECT oid FROM needed_type) OR t.typarray IN (SELECT oid FROM needed_type))
          ), object AS (
            SELECT 'pg_class'::regclass AS classid, oid, key FROM relation
            UNION ALL
            SELECT 'pg_proc'::regclass, oid,
                   '#{CreationOrder::FUNCTION_PREFIX}' || proname || '(' || pg_get_function_identity_arguments(oid) || ')'
            FROM pg_proc
            WHERE pronamespace = %<schema>s::regnamespace
            UNION ALL
            SELECT d.classid, d.objid, type.key
            FROM type
            JOIN pg_depend d ON d.refclassid = 'pg_type'::regclass AND d.refobjid = type.oid
              AND d.classid = 'pg_proc'::regclass AND d.deptype = 'i'
            UNION ALL
            SELECT 'pg_type'::regclass, oid, key FROM type
            UNION ALL
            SELECT 'pg_type'::regclass, typarray, key FROM type WHERE typarray <> 0
            UNION ALL
            SELECT 'pg_type'::regclass, unnest(ARRAY[multirange.oid, multirange.typarray]), type.key
            FROM type
            JOIN pg_type multirange ON multirange.oid = type.rngmultitypid
            UNION ALL
            SELECT 'pg_collation'::regclass, oid, '#{CreationOrder::COLLATION_PREFIX}' || collname
            FROM pg_collation WHERE collnamespace = %<schema>s::regnamespace
            UNION ALL
            SELECT 'pg_ts_dict'::regclass, oid, '#{CreationOrder::TEXT_SEARCH_PREFIX}dictionary:' || dictname
            FROM pg_ts_dict WHERE dictnamespace = %<schema>s::regnamespace
            UNION ALL
            SELECT 'pg_ts_config'::regclass, oid, '#{CreationOrder::TEXT_SEARCH_PREFIX}configuration:' || cfgname
            FROM pg_ts_config WHERE cfgnamespace = %<schema>s::regnamespace
          ), dependent AS (
            SELECT classid, oid, key, NULL AS owner FROM object
            UNION ALL
            SELECT 'pg_class'::regclass, c.oid, type.key, NULL
            FROM type
            JOIN pg_class c ON c.oid = type.typrelid AND c.relkind = 'c'
            UNION ALL
            SELECT 'pg_rewrite'::regclass, r.oid, relation.key, NULL
            FROM pg_rewrite r
            JOIN relation ON relation.oid = r.ev_class
            WHERE r.ev_type = '1'
            UNION ALL
            SELECT 'pg_attrdef'::regclass, ad.oid,
                   CASE WHEN own.node THEN '#{CreationOrder::DEFAULT_PREFIX}' || relation.name || '.' || a.attname ELSE relation.key END,
                   CASE WHEN own.node THEN relation.key END
            FROM pg_attrdef ad
            JOIN relation ON relation.oid = ad.adrelid
            JOIN pg_attribute a ON a.attrelid = ad.adrelid AND a.attnum = ad.adnum
            CROSS JOIN LATERAL (SELECT relation.relkind <> 'v' AND a.attgenerated = '' AS node) own
            UNION ALL
            SELECT 'pg_constraint'::regclass, con.oid, '#{CreationOrder::CHECK_PREFIX}' || relation.name || '.' || con.conname, relation.key
            FROM pg_constraint con
            JOIN relation ON relation.oid = con.conrelid
            WHERE con.contype = 'c'
            UNION ALL
            SELECT 'pg_constraint'::regclass, con.oid, type.key, NULL
            FROM pg_constraint con
            JOIN type ON type.oid = con.contypid
            UNION ALL
            SELECT 'pg_class'::regclass, i.indexrelid,
                   CASE WHEN relation.relkind = 'm' OR i.indisexclusion THEN relation.key
                        ELSE '#{CreationOrder::INDEX_PREFIX}' || c.relname END, NULL
            FROM pg_index i
            JOIN relation ON relation.oid = i.indrelid
            JOIN pg_class c ON c.oid = i.indexrelid
            UNION ALL
            SELECT 'pg_statistic_ext'::regclass, s.oid,
                   CASE WHEN relation.relkind = 'm' THEN relation.key ELSE '#{CreationOrder::STATISTICS_PREFIX}' || s.stxname END, NULL
            FROM pg_statistic_ext s
            JOIN relation ON relation.oid = s.stxrelid
          ), edge AS (
            SELECT dependent.key, dependent.owner, object.key AS needs
            FROM pg_depend d
            JOIN dependent ON dependent.classid = d.classid AND dependent.oid = d.objid
            JOIN object ON object.classid = d.refclassid AND object.oid = d.refobjid
            WHERE (d.deptype = 'n' OR (d.deptype = 'a' AND d.refclassid = 'pg_proc'::regclass)) AND dependent.key <> object.key
              AND (dependent.owner IS NULL OR d.refclassid <> 'pg_class'::regclass
                OR (d.refobjsubid = 0 AND d.refobjid NOT IN (SELECT seqrelid FROM pg_sequence)))
          )
          SELECT key COLLATE "C", needs COLLATE "C" FROM edge
          UNION
          SELECT owner, key FROM edge WHERE owner IS NOT NULL
          UNION
          SELECT thesaurus.key, object.key
          FROM pg_ts_dict d
          JOIN pg_ts_template t ON t.oid = d.dicttemplate AND t.tmplname = 'thesaurus'
          JOIN object thesaurus ON thesaurus.classid = 'pg_ts_dict'::regclass AND thesaurus.oid = d.oid
          JOIN object ON object.classid = 'pg_ts_dict'::regclass
          JOIN pg_ts_dict used ON used.oid = object.oid AND used.dicttemplate <> d.dicttemplate
          ORDER BY 1, 2
        SQL

        # PostgreSQL does not look into a body given as a string, so pg_depend does not say what it reads
        BODIES_SQL = <<~SQL.freeze
          SELECT '#{CreationOrder::FUNCTION_PREFIX}' || proname || '(' || pg_get_function_identity_arguments(oid) || ')', proname, prosrc
          FROM pg_proc
          WHERE pronamespace = %<schema>s::regnamespace
          ORDER BY proname, oid
        SQL

        private_constant :DEPENDENCIES_SQL, :BODIES_SQL

        # Dependencies between the objects of the dumped schema
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Hash<String, Array<String>>] CreationOrder key => keys it depends on
        def fetch_dependencies(connection)
          rows = select_in_dumped_schema(connection, DEPENDENCIES_SQL)
          add_opaque_reads(connection, rows.group_by(&:first).transform_values { |edges| edges.map(&:last) })
        end

        private

        # Lets materialized views wait for what the bodies of their functions name
        #
        # Creating a materialized view runs its query, so what a function reads or calls must exist by then.
        # A name found in a body is only a hint: it never overrules a recorded dependency.
        #
        # @param dependencies [Hash<String, Array<String>>] Recorded dependencies
        # @return [Hash<String, Array<String>>] Dependencies including the hints
        def add_opaque_reads(connection, dependencies)
          views = select_in_dumped_schema(connection, <<~SQL.squish).to_h { |name, kind| [CreationOrder.relation_key(name), kind] }
            SELECT relname, relkind FROM pg_class
            WHERE relkind IN ('v', 'm') AND relnamespace = %<schema>s::regnamespace ORDER BY relname
          SQL
          callers = views.filter_map do |view, kind|
            view if kind == 'm' && everything_reached(dependencies, view).any? { |key| key.start_with?(CreationOrder::FUNCTION_PREFIX) }
          end
          return dependencies if callers.empty?

          types = dependencies.keys.select { |key| key.start_with?(CreationOrder::TYPE_PREFIX) }
          reads = dependencies.merge(names_in_bodies(connection, views.keys + types)) { |_, recorded, named| recorded | named }
          dependents = Hash.new { |keys, key| keys[key] = [] }
          dependencies.each { |key, needs| needs.each { |need| dependents[need] << key } }
          callers.each do |view|
            hints = everything_reached(reads, view) - everything_reached(dependencies, view) - everything_reached(dependents, view)
            hints.each { |hint| dependents[hint] << view }
            dependencies[view] = (dependencies[view] + hints).sort if hints.any?
          end
          dependencies
        end

        # @param objects [Array<String>] Keys of the views and types to look for
        # @return [Hash<String, Array<String>>] Function key => functions and given objects its body names
        def names_in_bodies(connection, objects)
          bodies = select_in_dumped_schema(connection, BODIES_SQL)
          keys = bodies.group_by { |_, name, _| name }.transform_values { |rows| rows.map(&:first) }
          objects.each { |key| (keys[key.split(':', 2).last] ||= []) << key }

          bodies.to_h { |function, _, body| [function, names(body).flat_map { |name| keys.fetch(name, []) }] }
        end

        # @return [Array<String>] Everything in the body that can be a name: words as they are and in
        #   lower case, as PostgreSQL reads them without quotes, and what stands in double quotes
        def names(body)
          words = body.scan(/[[:word:]]+/)
          quoted = body.scan(/"((?:[^"]|"")+)"/).map { |(name)| name.gsub('""', '"') }
          (words + words.map { |word| word.downcase(:ascii) } + quoted).uniq
        end

        # @param edges [Hash<String, Array<String>>] Key => what it needs, or what needs it
        # @return [Array<String>] The key and all it is connected to, directly or through other objects
        def everything_reached(edges, key)
          reached = [key]
          seen = reached.to_set
          # Grows while it is iterated
          reached.each { |current| reached.concat(edges.fetch(current, []).select { |following| seen.add?(following) }) }
        end

        # @param sql [String] Query with a %<schema>s placeholder
        # @return [Array<Array>] Rows
        def select_in_dumped_schema(connection, sql)
          connection.select_rows(format(sql, schema: connection.quote(DUMPED_SCHEMA)))
        end
      end
    end
  end
end
