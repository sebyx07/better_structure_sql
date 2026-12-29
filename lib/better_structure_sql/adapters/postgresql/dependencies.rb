# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # What each object needs to exist before it can be created, from pg_depend
      module Dependencies
        # The relations of the dumped schema, by the one whose statement creates them: partitions come with
        # their root table, or the topmost one that is dumped (see {Tables#fetch_tables}), and the sequence of an
        # identity or serial column with the table of that column
        RELATIONS_SQL = <<~SQL.freeze
          SELECT c.oid, c.reltype, c.relkind, c.relname, creator.oid <> c.oid AS comes_with_table,
                 COALESCE(root.relname, creator.relname) AS name,
                 '#{CreationOrder::RELATION_PREFIX}' || COALESCE(root.relname, creator.relname) AS key
          FROM pg_class c
          LEFT JOIN pg_depend owner ON c.relkind = 'S' AND owner.classid = 'pg_class'::regclass
            AND owner.objid = c.oid AND (owner.deptype = 'i' OR (owner.deptype = 'a' AND c.oid = ANY (%<serial_sequences>s::oid[])))
          JOIN pg_class creator ON creator.oid = COALESCE(owner.refobjid, c.oid)
          LEFT JOIN LATERAL (
            SELECT ancestor.relname
            FROM (
              SELECT p.relname, depth, bool_and(p.relnamespace = creator.relnamespace AND NOT EXISTS (
                SELECT 1 FROM pg_depend ext WHERE ext.classid = 'pg_class'::regclass AND ext.objid = p.oid AND ext.deptype = 'e'
              )) OVER (ORDER BY depth) AS dumped
              FROM pg_partition_ancestors(creator.oid) WITH ORDINALITY AS a (relid, depth)
              JOIN pg_class p ON p.oid = a.relid
            ) ancestor
            WHERE ancestor.dumped
            ORDER BY ancestor.depth DESC
            LIMIT 1
          ) root ON creator.relispartition
          WHERE c.relnamespace = %<schema>s::regnamespace AND c.relkind IN ('r', 'p', 'f', 'v', 'm', 'S')
        SQL

        # Names every object of the dumped schema once, then joins pg_depend on both sides.
        #
        # object:    what can be needed. Arrays, multiranges and range constructors count as their
        #            type, row types as their relation, relations as in RELATIONS_SQL.
        #            Every relation has a row type, so only those something needs are looked at.
        # extension_member: comes with CREATE EXTENSION, so nothing has to exist for it.
        # dependent: what needs something, by the statement that creates it. Nothing of a foreign table: it is not
        #            dumped, and as a partition it would count as its root.
        #   - views: their query (rule _RETURN; other rules are created later)
        #   - materialized views: their query
        #   - tables: column types, parents, functions of the partition key and of generated columns
        #   - column defaults, checks and exclusion constraints, also the checks of a domain: nodes of their own
        #     ("default:relation.column", "check:table.constraint") that the table, view or domain needs,
        #     because they can also be added later. So are the indexes and statistics of a materialized view
        #     ("view_index:name", "view_statistics:name"). For those of a relation, what exists by then is left
        #     out: the columns of the table, sequences (one that comes with a table only in that table) and the
        #     view of a view's default. Another relation is a constant, 't'::regclass, which is looked up when
        #     the table is created
        #     (PostgreSQL 14 records what a generated column uses as automatic dependencies of the table)
        #   - the default of a domain ("domain_default:name"): what the domain needs besides its base type and collation
        #   - table indexes ("index:name") and extended statistics ("statistics:name")
        #   - routines (signature, BEGIN ATOMIC body), custom types (attributes, base type, subtype,
        #     support functions), collations and text search objects.
        #     A thesaurus names a dictionary in its options, which pg_depend does not record: it
        #     needs every dictionary that is not a thesaurus
        # edge:      both sides joined, and what is needed when that is a sequence which comes with its table.
        #            FULL JOIN and num_nulls stand for JOIN, because PostgreSQL has no nested loop for a full join.
        #            Without statistics, as after a load, it takes thousands of rows for one, and would build one side
        #            again for every row of the other: 30 seconds instead of one.
        DEPENDENCIES_SQL = <<~SQL.freeze
          WITH needed_type AS (
            SELECT DISTINCT refobjid AS oid FROM pg_depend WHERE refclassid = 'pg_type'::regclass AND deptype IN ('n', 'a')
          ), relation AS (
            #{RELATIONS_SQL}
          ), type AS (
            SELECT t.oid, t.typname, t.typarray, t.typrelid, r.rngmultitypid, '#{CreationOrder::TYPE_PREFIX}' || t.typname AS key
            FROM pg_type t
            LEFT JOIN pg_class c ON c.oid = t.typrelid
            LEFT JOIN pg_range r ON r.rngtypid = t.oid
            WHERE t.typnamespace = %<schema>s::regnamespace AND t.typtype IN ('e', 'c', 'd', 'r') AND COALESCE(c.relkind, 'c') = 'c'
            UNION ALL
            SELECT t.oid, t.typname, t.typarray, t.typrelid, NULL, relation.key
            FROM relation
            JOIN pg_type t ON t.oid = relation.reltype
            WHERE t.oid IN (SELECT oid FROM needed_type) OR t.typarray IN (SELECT oid FROM needed_type)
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
          ), extension_member AS (
            SELECT object.key
            FROM object
            JOIN pg_depend ext ON ext.classid = object.classid AND ext.objid = object.oid AND ext.deptype = 'e'
          ), dependent AS (
            SELECT classid, oid, key, NULL AS owner FROM object
            WHERE classid <> 'pg_class'::regclass OR oid NOT IN (SELECT oid FROM relation WHERE relkind = 'f')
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
            JOIN relation ON relation.oid = ad.adrelid AND relation.relkind <> 'f'
            JOIN pg_attribute a ON a.attrelid = ad.adrelid AND a.attnum = ad.adnum
            UNION ALL
            SELECT 'pg_constraint'::regclass, con.oid, '#{CreationOrder::CHECK_PREFIX}' || relation.name || '.' || con.conname, relation.key
            FROM pg_constraint con
            JOIN relation ON relation.oid = con.conrelid AND relation.relkind <> 'f'
            WHERE con.contype = 'c'
            UNION ALL
            SELECT 'pg_constraint'::regclass, con.oid, '#{CreationOrder::CHECK_PREFIX}' || type.typname || '.' || con.conname, type.key
            FROM pg_constraint con
            JOIN type ON type.oid = con.contypid
            UNION ALL
            SELECT 'pg_class'::regclass, i.indexrelid,
                   CASE WHEN relation.relkind = 'm' THEN '#{CreationOrder::VIEW_INDEX_PREFIX}' || c.relname
                        WHEN i.indisexclusion THEN '#{CreationOrder::CHECK_PREFIX}' || relation.name || '.' || c.relname
                        ELSE '#{CreationOrder::INDEX_PREFIX}' || c.relname END,
                   CASE WHEN relation.relkind = 'm' OR i.indisexclusion THEN relation.key END
            FROM pg_index i
            JOIN relation ON relation.oid = i.indrelid
            JOIN pg_class c ON c.oid = i.indexrelid
            UNION ALL
            SELECT 'pg_statistic_ext'::regclass, s.oid,
                   CASE WHEN relation.relkind = 'm' THEN '#{CreationOrder::VIEW_STATISTICS_PREFIX}' ELSE '#{CreationOrder::STATISTICS_PREFIX}' END
                     || s.stxname,
                   CASE WHEN relation.relkind = 'm' THEN relation.key END
            FROM pg_statistic_ext s
            JOIN relation ON relation.oid = s.stxrelid
          ), dependency AS (
            SELECT classid, objid, refclassid, refobjid, refobjsubid
            FROM pg_depend
            WHERE deptype = 'n' OR (deptype = 'a' AND classid = 'pg_class'::regclass AND (refclassid <> 'pg_class'::regclass OR objsubid > 0))
          ), edge AS (
            SELECT COALESCE('#{CreationOrder::DOMAIN_DEFAULT_PREFIX}' || domain.typname, dependent.key) AS key,
                   CASE WHEN domain.oid IS NULL THEN dependent.owner ELSE dependent.key END AS owner, object.key AS needs,
                   CASE WHEN d.refclassid = 'pg_class'::regclass AND d.refobjid IN (SELECT oid FROM relation WHERE relkind = 'S' AND comes_with_table)
                     THEN d.refobjid END AS sequence
            FROM dependency d
            FULL JOIN dependent ON dependent.classid = d.classid AND dependent.oid = d.objid
            FULL JOIN object ON object.classid = d.refclassid AND object.oid = d.refobjid
            LEFT JOIN pg_type domain ON d.classid = 'pg_type'::regclass AND domain.oid = d.objid AND domain.typtype = 'd'
              AND d.refclassid <> 'pg_collation'::regclass AND (d.refclassid <> 'pg_type'::regclass OR d.refobjid <> domain.typbasetype)
            WHERE num_nulls(dependent.key, object.key) = 0
              AND (dependent.key <> object.key OR domain.oid IS NOT NULL)
              AND COALESCE(dependent.owner, dependent.key) NOT IN (SELECT key FROM extension_member)
              AND (object.key = dependent.owner AND dependent.key LIKE 'view\\_%%') IS NOT TRUE
              AND (dependent.owner IS NULL OR dependent.owner LIKE '#{CreationOrder::TYPE_PREFIX}%%' OR d.refclassid <> 'pg_class'::regclass
                OR (d.refobjsubid = 0
                  AND d.refobjid NOT IN (SELECT oid FROM relation WHERE relkind = 'S' AND NOT comes_with_table)
                  AND (object.key <> dependent.owner OR d.refobjid NOT IN (SELECT oid FROM relation WHERE relkind IN ('S', 'v')))))
          )
          SELECT key COLLATE "C", needs COLLATE "C", sequence FROM edge
          UNION
          SELECT owner, key, NULL FROM edge WHERE owner IS NOT NULL
          UNION
          SELECT thesaurus.key, object.key, NULL
          FROM pg_ts_dict d
          JOIN pg_ts_template t ON t.oid = d.dicttemplate AND t.tmplname = 'thesaurus'
          JOIN object thesaurus ON thesaurus.classid = 'pg_ts_dict'::regclass AND thesaurus.oid = d.oid
          JOIN object ON object.classid = 'pg_ts_dict'::regclass
          JOIN pg_ts_dict used ON used.oid = object.oid AND used.dicttemplate <> d.dicttemplate
          ORDER BY 1, 2, 3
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

        # What runs its functions when a materialized view is created: its query, its indexes, the checks of its types
        RUN_PREFIXES = [
          CreationOrder::FUNCTION_PREFIX, CreationOrder::TYPE_PREFIX, CreationOrder::CHECK_PREFIX,
          CreationOrder::VIEW_INDEX_PREFIX, CreationOrder::VIEW_STATISTICS_PREFIX
        ].freeze

        private_constant :RELATIONS_SQL, :DEPENDENCIES_SQL, :BODIES_SQL, :COMMENT_OR_QUOTED, :RUN_PREFIXES

        # Dependencies between the objects of the dumped schema
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Hash<String, Array<String>>] CreationOrder key => keys it depends on
        def fetch_dependencies(connection)
          sequences = sequence_rows(connection)
          edges = select_in_dumped_schema(connection, DEPENDENCIES_SQL, sequences)
          edges = select_in_dumped_schema(connection, DEPENDENCIES_SQL, sequences) if separate_sequences(sequences, edges)
          add_opaque_reads(connection, edges.group_by(&:first).transform_values { |rows| rows.pluck(1).uniq }, sequences)
        end

        private

        # Gives sequences a statement of their own, in front of all tables, when their table needs what uses them: a
        # default that calls a function which reads the sequence, two tables that use the sequences of each other.
        #
        # An object that an option leaves out cannot change this: the table would not load without it.
        #
        # @param sequences [Array<Hash>] Rows of {Sequences#sequence_rows}. Those sequences lose their 'serial' type
        # @param edges [Array<Array(String, String, Integer)>] Rows of DEPENDENCIES_SQL
        # @return [Boolean] Whether there are any
        def separate_sequences(sequences, edges)
          users = edges.select(&:last)
          return false if users.empty?

          resolver = DependencyResolver.new
          edges.group_by(&:first).each { |key, rows| resolver.add_object(key, depends_on: rows.pluck(1)) }
          cycles = resolver.cycles.each_with_index.flat_map { |keys, index| keys.map { |key| [key, index] } }.to_h
          needed = users.select { |key, needs, _| cycles.key?(key) && cycles[key] == cycles[needs] }.to_set(&:last)
          sequences.select { |row| row['serial'] && needed.include?(row['oid']) }.each { |row| row['serial'] = nil }.any?
        end

        # Lets materialized views wait for what the bodies of their functions name
        #
        # Creating a materialized view runs its query, so what a function reads or calls must exist by then.
        # A name found in a body is only a hint: it never overrules a recorded dependency.
        #
        # @param dependencies [Hash<String, Array<String>>] Recorded dependencies
        # @param sequences [Array<Hash>] Rows of {Sequences#sequence_rows}
        # @return [Hash<String, Array<String>>] Dependencies including the hints
        def add_opaque_reads(connection, dependencies, sequences)
          materialized, views = select_in_dumped_schema(connection, <<~SQL.squish).partition(&:last).map { |rows| rows.to_set(&:first) }
            SELECT '#{CreationOrder::RELATION_PREFIX}' || relname, relkind = 'm' FROM pg_class
            WHERE relkind IN ('v', 'm') AND relnamespace = %<schema>s::regnamespace ORDER BY relname
          SQL
          recorded = materialized.index_with { |view| used_by_query(dependencies, view, views) }
          recorded.select! { |_, used| used.any? { |key| key.start_with?(CreationOrder::FUNCTION_PREFIX) } }
          return dependencies if recorded.empty?

          types = dependencies.keys.select { |key| key.start_with?(CreationOrder::TYPE_PREFIX) }
          reads = dependencies.merge(names_in_bodies(connection, types, sequences)) { |_, needs, named| needs | named }
          recorded.each do |view, used|
            hints = (used_by_query(reads, view, views) - used).reject { |hint| everything_reached(dependencies, hint).include?(view) }
            dependencies[view] = (dependencies[view] + hints).sort if hints.any?
          end
          dependencies
        end

        # What creating a materialized view uses: relations, and through views, types, functions, indexes and
        # checks what these use. The query reads the rows of a table or another materialized view as they are, whatever made them.
        #
        # @param edges [Hash<String, Array<String>>] Key => what it uses
        # @param views [Set<String>] Keys of the views that are not materialized
        # @return [Array<String>] Keys, starting with the materialized view itself
        def used_by_query(edges, materialized_view, views)
          everything_reached(edges, materialized_view) { |key| views.include?(key) || key.start_with?(*RUN_PREFIXES) }
        end

        # @param types [Array<String>] Keys of the types to look for
        # @param sequences [Array<Hash>] Rows of {Sequences#sequence_rows}
        # @return [Hash<String, Array<String>>] Function key => functions, relations and given types its body names
        def names_in_bodies(connection, types, sequences)
          bodies = select_in_dumped_schema(connection, BODIES_SQL)
          relations = select_in_dumped_schema(connection, "SELECT relname, key FROM (#{RELATIONS_SQL}) relation ORDER BY relname", sequences)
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

        # @param sql [String] Query with a %<schema>s placeholder, and %<serial_sequences>s in RELATIONS_SQL
        # @param sequences [Array<Hash>] Rows of {Sequences#sequence_rows}
        # @return [Array<Array>] Rows
        def select_in_dumped_schema(connection, sql, sequences = [])
          serial = sequences.select { |row| row['serial'] }.pluck('oid')
          connection.select_rows(format(sql, schema: connection.quote(DUMPED_SCHEMA), serial_sequences: connection.quote("{#{serial.join(',')}}")))
        end
      end
    end
  end
end
