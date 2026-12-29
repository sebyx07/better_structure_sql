# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Comments on database objects
      #
      # Collations, text search objects, statistics, rules, policies and materialized views
      # are dumped together with their comment; every other commented object is listed here.
      module Comments
        # Object types in dump order
        COMMENTED_TYPES = %w[
          table column index view function procedure
          type attribute domain domain_constraint aggregate sequence constraint trigger
        ].freeze

        private_constant :COMMENTED_TYPES

        # Fetch comments on database objects
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Comments in dump order with :object_type (a key of
        #   Generators::CommentGenerator::TARGETS), :object_name, :signature (quoted name and argument
        #   types of a routine), :parent and :parent_type (the relation, composite type or domain it is
        #   part of; a constraint trigger's constraint has the :parent_type trigger), :schema (only
        #   when the bare name would find another object, like one of pg_catalog) and :comment
        def fetch_comments(connection)
          query = <<~SQL.squish
            SELECT o.object_type, o.object_name, o.signature, o.parent, o.parent_type, o.comment,
              CASE WHEN NOT o.visible THEN '#{DUMPED_SCHEMA}' END AS schema
            FROM (#{commented_objects_query}) o
            WHERE NOT EXISTS (
              SELECT 1 FROM pg_depend ext
              WHERE ext.classid = o.owner_classoid AND ext.objid = o.owner_oid AND ext.deptype = 'e'
            )
            ORDER BY array_position(ARRAY[#{COMMENTED_TYPES.map { |type| connection.quote(type) }.join(', ')}], o.object_type),
              CASE WHEN o.object_type <> 'index' THEN o.parent END COLLATE "C", o.position,
              coalesce(o.signature, o.object_name) COLLATE "C"
          SQL

          connection.select_all(query).map do |row|
            {
              object_type: row['object_type'].to_sym,
              object_name: row['object_name'],
              signature: row['signature'],
              parent: row['parent'],
              parent_type: row['parent_type']&.to_sym,
              schema: row['schema'],
              comment: row['comment']
            }
          end
        end

        private

        # One SELECT per catalog whose objects COMMENT ON can name
        #
        # The owner is what an extension has as its member: the object itself, or the
        # table, domain or range type it is part of. PostgreSQL 14 marks the triggers a partition gets
        # from its parent as internal, like those of a foreign key (which have a tgconstrrelid).
        # {Indexes} skips an invalid index unless it is partitioned. The columns of an inheritance child are
        # listed by name: a reload can move them.
        #
        # @return [String] SQL query string
        def commented_objects_query
          <<~SQL
            SELECT #{relation_type_case} AS object_type, c.relname::text AS object_name, NULL AS signature, NULL AS parent, NULL AS parent_type,
              0 AS position, d.description AS comment, pg_table_is_visible(c.oid) AS visible,
              'pg_class'::regclass AS owner_classoid, c.oid AS owner_oid
            FROM pg_description d
            JOIN pg_class c ON c.oid = d.objoid
            WHERE d.classoid = 'pg_class'::regclass AND d.objsubid = 0
              AND c.relkind IN ('r', 'p', 'v', 'S') AND #{in_dumped_schema('c.relnamespace')}
            UNION ALL
            SELECT CASE c.relkind WHEN 'c' THEN 'attribute' ELSE 'column' END, a.attname, NULL, c.relname, #{relation_type_case},
              CASE WHEN c.relispartition OR NOT EXISTS (SELECT 1 FROM pg_inherits i WHERE i.inhrelid = c.oid) THEN a.attnum ELSE 0 END,
              d.description, pg_table_is_visible(c.oid), 'pg_class'::regclass, c.oid
            FROM pg_description d
            JOIN pg_class c ON c.oid = d.objoid
            JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum = d.objsubid
            WHERE d.classoid = 'pg_class'::regclass
              AND c.relkind IN ('r', 'p', 'v', 'm', 'c') AND #{in_dumped_schema('c.relnamespace')}
            UNION ALL
            SELECT 'index', ic.relname, NULL, c.relname, #{relation_type_case},
              0, d.description, pg_table_is_visible(ic.oid), 'pg_class'::regclass, c.oid
            FROM pg_description d
            JOIN pg_index i ON i.indexrelid = d.objoid
            JOIN pg_class ic ON ic.oid = i.indexrelid
            JOIN pg_class c ON c.oid = i.indrelid
            WHERE d.classoid = 'pg_class'::regclass AND (i.indisvalid OR ic.relkind = 'I') AND #{in_dumped_schema('c.relnamespace')}
            UNION ALL
            SELECT CASE p.prokind WHEN 'p' THEN 'procedure' WHEN 'a' THEN 'aggregate' ELSE 'function' END,
              p.proname, format('%I(%s)', p.proname,
                CASE WHEN p.prokind = 'a' AND p.pronargs = 0 THEN '*' ELSE pg_get_function_identity_arguments(p.oid) END),
              NULL, NULL, 0, d.description, pg_function_is_visible(p.oid), 'pg_proc'::regclass, p.oid
            FROM pg_description d
            JOIN pg_proc p ON p.oid = d.objoid
            WHERE d.classoid = 'pg_proc'::regclass AND #{in_dumped_schema('p.pronamespace')}
            UNION ALL
            SELECT CASE t.typtype WHEN 'd' THEN 'domain' ELSE 'type' END, t.typname, NULL, NULL, NULL,
              0, d.description, pg_type_is_visible(t.oid), 'pg_type'::regclass, COALESCE(r.rngtypid, t.oid)
            FROM pg_description d
            JOIN pg_type t ON t.oid = d.objoid
            LEFT JOIN pg_class c ON c.oid = t.typrelid
            LEFT JOIN pg_range r ON r.rngmultitypid = t.oid
            WHERE d.classoid = 'pg_type'::regclass
              AND t.typtype IN ('e', 'c', 'd', 'r', 'm') AND (c.oid IS NULL OR c.relkind = 'c') AND #{in_dumped_schema('t.typnamespace')}
            UNION ALL
            SELECT 'constraint', con.conname, NULL, c.relname, CASE con.contype WHEN 't' THEN 'trigger' ELSE 'table' END,
              0, d.description, pg_table_is_visible(c.oid), 'pg_class'::regclass, c.oid
            FROM pg_description d
            JOIN pg_constraint con ON con.oid = d.objoid
            JOIN pg_class c ON c.oid = con.conrelid
            WHERE d.classoid = 'pg_constraint'::regclass AND c.relkind <> 'f' AND #{in_dumped_schema('c.relnamespace')}
            UNION ALL
            SELECT 'domain_constraint', con.conname, NULL, t.typname, 'domain',
              0, d.description, pg_type_is_visible(t.oid), 'pg_type'::regclass, t.oid
            FROM pg_description d
            JOIN pg_constraint con ON con.oid = d.objoid
            JOIN pg_type t ON t.oid = con.contypid
            WHERE d.classoid = 'pg_constraint'::regclass AND #{in_dumped_schema('t.typnamespace')}
            UNION ALL
            SELECT 'trigger', tg.tgname, NULL, c.relname, #{relation_type_case},
              0, d.description, pg_table_is_visible(c.oid), 'pg_class'::regclass, c.oid
            FROM pg_description d
            JOIN pg_trigger tg ON tg.oid = d.objoid
            JOIN pg_class c ON c.oid = tg.tgrelid
            WHERE d.classoid = 'pg_trigger'::regclass AND (NOT tg.tgisinternal OR tg.tgparentid <> 0 AND tg.tgconstrrelid = 0)
              AND c.relkind <> 'f' AND #{in_dumped_schema('c.relnamespace')}
          SQL
        end

        # @return [String] SQL expression naming the kind of the relation c
        def relation_type_case
          <<~SQL
            CASE c.relkind WHEN 'v' THEN 'view' WHEN 'm' THEN 'materialized_view'
              WHEN 'S' THEN 'sequence' WHEN 'c' THEN 'type' ELSE 'table' END
          SQL
        end

        # @param namespace_column [String] Column holding a pg_namespace oid
        # @return [String] SQL condition
        def in_dumped_schema(namespace_column)
          "#{namespace_column} = (SELECT oid FROM pg_namespace WHERE nspname = '#{DUMPED_SCHEMA}')"
        end
      end
    end
  end
end
