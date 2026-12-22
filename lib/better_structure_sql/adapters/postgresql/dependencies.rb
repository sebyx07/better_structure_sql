# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # What each object needs to exist before it can be created, from pg_depend
      module Dependencies
        # The relations of the dumped schema, by the one whose statement creates them: partitions come with
        # their root table, the sequence of an identity column with the table of that column
        RELATIONS_SQL = <<~SQL.freeze
          SELECT c.oid, c.reltype, c.relkind, c.relname, creator.oid <> c.oid AS is_identity_sequence,
                 COALESCE(root.relname, creator.relname) AS name,
                 '#{CreationOrder::RELATION_PREFIX}' || COALESCE(root.relname, creator.relname) AS key
          FROM pg_class c
          LEFT JOIN pg_depend identity ON c.relkind = 'S' AND identity.classid = 'pg_class'::regclass
            AND identity.objid = c.oid AND identity.deptype = 'i'
          JOIN pg_class creator ON creator.oid = COALESCE(identity.refobjid, c.oid)
          LEFT JOIN pg_class root ON root.oid = CASE WHEN creator.relispartition THEN pg_partition_root(creator.oid) END
          WHERE c.relnamespace = %<schema>s::regnamespace AND c.relkind IN ('r', 'p', 'f', 'v', 'm', 'S')
        SQL

        # Names every object of the dumped schema once, then joins pg_depend on both sides.
        #
        # object:    what can be needed. Arrays, multiranges and range constructors count as their
        #            type, row types as their relation, relations as in RELATIONS_SQL.
        #            Every relation has a row type, so only those something needs are looked at.
        # dependent: what needs something, by the statement that creates it:
        #   - views: their query (rule _RETURN; other rules are created later)
        #   - materialized views: their query, the indexes and the statistics written with them
        #   - tables: column types, parents, functions of the partition key, of generated columns
        #     and of exclusion constraints
        #   - column defaults and checks: nodes of their own ("default:relation.column",
        #     "check:table.constraint") that the table or view needs, because they can also be added later.
        #     What exists by then is left out: the columns of the table, sequences (one of an identity column
        #     only in its own table) and the view of a view's default. Another relation is a constant,
        #     't'::regclass, which is looked up when the table is created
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
            #{RELATIONS_SQL}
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
                   CASE WHEN a.attgenerated = '' THEN '#{CreationOrder::DEFAULT_PREFIX}' || relation.name || '.' || a.attname ELSE relation.key END,
                   CASE WHEN a.attgenerated = '' THEN relation.key END
            FROM pg_attrdef ad
            JOIN relation ON relation.oid = ad.adrelid
            JOIN pg_attribute a ON a.attrelid = ad.adrelid AND a.attnum = ad.adnum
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
                OR (d.refobjsubid = 0
                  AND d.refobjid NOT IN (SELECT oid FROM relation WHERE relkind = 'S' AND NOT is_identity_sequence)
                  AND (object.key <> dependent.owner OR d.refobjid NOT IN (SELECT oid FROM relation WHERE relkind IN ('S', 'v')))))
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
          SELECT '#{CreationOrder::FUNCTION_PREFIX}' || proname || '(' || pg_get_function_identity_arguments(p.oid) || ')', proname,
                 l.lanname IN ('sql', 'plpgsql'), prosrc
          FROM pg_proc p
          JOIN pg_language l ON l.oid = prolang
          WHERE pronamespace = %<schema>s::regnamespace
          ORDER BY proname, p.oid
        SQL

        # A comment of SQL or PL/pgSQL, or what can hold a "--" that is none: a string, a quoted name
        COMMENT_OR_QUOTED = %r{
          (?<comment> --[^\r\n]*+ | (?<block> /\*(?:[^/*]++|/(?!\*)|\*(?!/)|\g<block>)*+\*/ )) |
          (?<![[:word:]$])[eE]'(?:[^'\\]++|\\.|'')*+' | '[^']*+' | "[^"]*+" |
          (?<![[:word:]$])\$(?<tag>(?:[[:alpha:]_][[:word:]]*+)?+)\$.*?\$\k<tag>\$
        }mx

        private_constant :RELATIONS_SQL, :DEPENDENCIES_SQL, :BODIES_SQL, :COMMENT_OR_QUOTED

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
          materialized, views = select_in_dumped_schema(connection, <<~SQL.squish).partition(&:last).map { |rows| rows.to_set(&:first) }
            SELECT '#{CreationOrder::RELATION_PREFIX}' || relname, relkind = 'm' FROM pg_class
            WHERE relkind IN ('v', 'm') AND relnamespace = %<schema>s::regnamespace ORDER BY relname
          SQL
          recorded = materialized.index_with { |view| used_by_query(dependencies, view, views) }
          recorded.select! { |_, used| used.any? { |key| key.start_with?(CreationOrder::FUNCTION_PREFIX) } }
          return dependencies if recorded.empty?

          types = dependencies.keys.select { |key| key.start_with?(CreationOrder::TYPE_PREFIX) }
          reads = dependencies.merge(names_in_bodies(connection, types)) { |_, needs, named| needs | named }
          recorded.each do |view, used|
            hints = (used_by_query(reads, view, views) - used).reject { |hint| everything_reached(dependencies, hint).include?(view) }
            dependencies[view] = (dependencies[view] + hints).sort if hints.any?
          end
          dependencies
        end

        # What the query of a materialized view uses: relations, and through views, types and functions what these
        # use. It reads the rows of a table or another materialized view as they are, whatever made them.
        #
        # @param edges [Hash<String, Array<String>>] Key => what it uses
        # @param views [Set<String>] Keys of the views that are not materialized
        # @return [Array<String>] Keys, starting with the materialized view itself
        def used_by_query(edges, materialized_view, views)
          everything_reached(edges, materialized_view) do |key|
            views.include?(key) || key.start_with?(CreationOrder::FUNCTION_PREFIX, CreationOrder::TYPE_PREFIX)
          end
        end

        # @param types [Array<String>] Keys of the types to look for
        # @return [Hash<String, Array<String>>] Function key => functions, relations and given types its body names
        def names_in_bodies(connection, types)
          bodies = select_in_dumped_schema(connection, BODIES_SQL)
          relations = select_in_dumped_schema(connection, "SELECT relname, key FROM (#{RELATIONS_SQL}) relation ORDER BY relname")
          keys = Hash.new { |hash, name| hash[name] = [] }
          bodies.each { |function, name| keys[name] << function }
          relations.each { |name, key| keys[name] << key }
          types.each { |key| keys[key.delete_prefix(CreationOrder::TYPE_PREFIX)] << key }

          bodies.to_h { |function, _, sql, body| [function, names(sql ? without_comments(body) : body).flat_map { |name| keys.fetch(name, []) }] }
        end

        def without_comments(body)
          body.gsub(COMMENT_OR_QUOTED) { |text| Regexp.last_match[:comment] ? ' ' : text }
        end

        # @return [Array<String>] Everything in the body that can be a name: words as they are and in
        #   lower case, as PostgreSQL reads them without quotes, and what stands in double quotes.
        #   A "$" can be part of a name or end a quoted string: words are taken with and without it.
        def names(body)
          words = body.scan(/[[:word:]$]+/)
          words |= words.flat_map { |word| word.split('$') }
          quoted = body.scan(/"((?:[^"]|"")+)"/).map { |(name)| name.gsub('""', '"') }
          (words + words.map { |word| word.downcase(:ascii) } + quoted).uniq
        end

        # @param edges [Hash<String, Array<String>>] Key => what it needs
        # @yieldparam key [String] A key that was reached. Without a block all of them are followed
        # @yieldreturn [Boolean] Whether to follow it
        # @return [Array<String>] The given key and all it needs, directly or through other objects
        def everything_reached(edges, start)
          reached = [start]
          seen = reached.to_set
          # Grows while it is iterated
          reached.each do |key|
            next unless key == start || !block_given? || yield(key)

            reached.concat(edges.fetch(key, []).select { |following| seen.add?(following) })
          end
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
