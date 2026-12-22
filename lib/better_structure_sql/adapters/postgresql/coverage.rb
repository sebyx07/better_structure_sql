# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Objects a dump leaves out, for {Doctor}
      module Coverage
        # Why objects of a type are not in the dump. Types without a reason have no generator.
        UNDUMPED_REASONS = {
          'foreign-data wrapper' => 'connects this server to another one',
          'server' => 'its options can hold credentials',
          'user mapping' => 'its options can hold credentials',
          'publication' => 'replication is set up per server',
          'subscription' => 'its connection string can hold credentials',
          'event trigger' => 'only a superuser can create one',
          'type' => 'base types run C functions of the server'
        }.freeze

        SETTING_REASONS = {
          'comment' => 'not supported',
          'extension dependency' => 'not supported',
          'invalid index' => 'a failed CREATE INDEX CONCURRENTLY leaves it behind',
          'role' => 'belongs to the server; policies that name it: %<count>s',
          'tablespace' => 'belongs to the server; relations stored in it: %<count>s',
          'security label' => 'needs a label provider loaded by the server; labels: %<count>s',
          'database setting' => 'set with ALTER DATABASE or ALTER ROLE, not part of a schema'
        }.freeze

        # What to do, when that is not to create the object after a dump is loaded
        SETTING_FIXES = {
          'extension dependency' => 'Run ALTER ... DEPENDS ON EXTENSION again after a dump is loaded',
          'invalid index' => 'Rebuild it with REINDEX INDEX CONCURRENTLY, or drop it',
          'role' => 'Create it on every server before a dump is loaded'
        }.freeze

        # Columns that identify a row of UNDUMPED_SQL and NEEDED_SQL
        IDENTITY = %w[schema type name].freeze

        # Every object of the user that has no place in a dump: all objects of other schemas, and in
        # the dumped schema the kinds no generator writes (written = false). Extension members are
        # recreated by CREATE EXTENSION and internal objects by the object they belong to.
        # Objects of the server itself have oids below 16384.
        UNDUMPED_CTE = <<~SQL.freeze
          WITH RECURSIVE object AS (
            SELECT 'pg_class'::regclass AS classid, oid AS objid, relnamespace AS namespace, relkind <> 'f' AS written
            FROM pg_class WHERE relkind IN ('r', 'p', 'v', 'm', 'S', 'f')
            UNION ALL SELECT 'pg_namespace'::regclass, oid, oid, true FROM pg_namespace n
            WHERE NOT EXISTS (SELECT 1 FROM pg_extension WHERE extnamespace = n.oid)
            UNION ALL SELECT 'pg_proc'::regclass, oid, pronamespace, true FROM pg_proc
            UNION ALL SELECT 'pg_type'::regclass, oid, typnamespace, typtype NOT IN ('b', 'p') FROM pg_type
            UNION ALL SELECT 'pg_collation'::regclass, oid, collnamespace, true FROM pg_collation
            UNION ALL SELECT 'pg_statistic_ext'::regclass, oid, stxnamespace, true FROM pg_statistic_ext
            UNION ALL SELECT 'pg_ts_dict'::regclass, oid, dictnamespace, true FROM pg_ts_dict
            UNION ALL SELECT 'pg_ts_config'::regclass, oid, cfgnamespace, true FROM pg_ts_config
            UNION ALL SELECT 'pg_ts_parser'::regclass, oid, prsnamespace, false FROM pg_ts_parser
            UNION ALL SELECT 'pg_ts_template'::regclass, oid, tmplnamespace, false FROM pg_ts_template
            UNION ALL SELECT 'pg_conversion'::regclass, oid, connamespace, false FROM pg_conversion
            UNION ALL SELECT 'pg_operator'::regclass, oid, oprnamespace, false FROM pg_operator
            UNION ALL SELECT 'pg_opclass'::regclass, oid, opcnamespace, false FROM pg_opclass
            UNION ALL SELECT 'pg_opfamily'::regclass, oid, opfnamespace, false FROM pg_opfamily f
            WHERE NOT EXISTS ( -- created by CREATE OPERATOR CLASS
              SELECT 1 FROM pg_opclass WHERE opcfamily = f.oid AND opcname = opfname AND opcnamespace = opfnamespace
            )
            UNION ALL SELECT 'pg_cast'::regclass, oid, 0, false FROM pg_cast
            UNION ALL SELECT 'pg_transform'::regclass, oid, 0, false FROM pg_transform
            UNION ALL SELECT 'pg_language'::regclass, oid, 0, false FROM pg_language
            UNION ALL SELECT 'pg_am'::regclass, oid, 0, false FROM pg_am
            UNION ALL SELECT 'pg_foreign_data_wrapper'::regclass, oid, 0, false FROM pg_foreign_data_wrapper
            UNION ALL SELECT 'pg_foreign_server'::regclass, oid, 0, false FROM pg_foreign_server
            UNION ALL SELECT 'pg_user_mapping'::regclass, umid, 0, false FROM pg_user_mappings
            UNION ALL SELECT 'pg_event_trigger'::regclass, oid, 0, false FROM pg_event_trigger
            UNION ALL SELECT 'pg_publication'::regclass, oid, 0, false FROM pg_publication
            UNION ALL SELECT 'pg_subscription'::regclass, oid, 0, false FROM pg_subscription
            WHERE subdbid = (SELECT oid FROM pg_database WHERE datname = current_database())
          ), undumped AS (
            SELECT o.classid, o.objid, NULLIF(n.nspname, '#{DUMPED_SCHEMA}') AS schema
            FROM object o
            LEFT JOIN pg_namespace n ON n.oid = o.namespace
            WHERE o.objid >= 16384
              AND (n.oid IS NULL OR n.nspname !~ '^pg_' AND n.nspname <> 'information_schema')
              AND NOT (o.written AND n.nspname IS NOT DISTINCT FROM '#{DUMPED_SCHEMA}')
              AND NOT EXISTS (
                SELECT 1 FROM pg_depend d
                WHERE d.classid = o.classid AND d.objid = o.objid AND d.objsubid = 0 AND d.deptype IN ('e', 'i')
              )
          )
        SQL

        # Names come from pg_identify_object: they do not depend on the search path and never
        # include options, which hold credentials
        UNDUMPED_SQL = <<~SQL.freeze
          #{UNDUMPED_CTE}
          SELECT u.schema, i.type, CASE WHEN u.schema IS NULL THEN i.identity END AS name, count(*) AS count
          FROM undumped u
          CROSS JOIN LATERAL pg_identify_object(u.classid, u.objid, 0) i
          GROUP BY 1, 2, 3
        SQL

        # One dumped object per undumped object that cannot be created without it. The array type,
        # row type, ... of an undumped object count as the object.
        NEEDED_SQL = <<~SQL.freeze
          #{UNDUMPED_CTE}, part AS (
            SELECT classid, objid, classid AS undumped_classid, objid AS undumped_objid FROM undumped
            UNION
            SELECT d.classid, d.objid, p.undumped_classid, p.undumped_objid
            FROM part p
            JOIN pg_depend d ON d.refclassid = p.classid AND d.refobjid = p.objid AND d.deptype = 'i'
          )
          SELECT u.schema, i.type, CASE WHEN u.schema IS NULL THEN i.identity END AS name,
                 min(CASE WHEN rew.rulename = '_RETURN' THEN pg_describe_object('pg_class'::regclass, rew.ev_class, 0)
                          ELSE pg_describe_object(d.classid, d.objid, d.objsubid) END COLLATE "C") AS needed_by
          FROM part p
          JOIN undumped u ON u.classid = p.undumped_classid AND u.objid = p.undumped_objid
          CROSS JOIN LATERAL pg_identify_object(u.classid, u.objid, 0) i
          JOIN pg_depend d ON d.refclassid = p.classid AND d.refobjid = p.objid
          LEFT JOIN pg_attrdef def ON d.classid = 'pg_attrdef'::regclass AND def.oid = d.objid
          LEFT JOIN pg_constraint con ON d.classid = 'pg_constraint'::regclass AND con.oid = d.objid
          LEFT JOIN pg_rewrite rew ON d.classid = 'pg_rewrite'::regclass AND rew.oid = d.objid
          LEFT JOIN pg_trigger trg ON d.classid = 'pg_trigger'::regclass AND trg.oid = d.objid
          LEFT JOIN pg_policy pol ON d.classid = 'pg_policy'::regclass AND pol.oid = d.objid
          LEFT JOIN pg_class rel ON rel.oid = CASE d.classid WHEN 'pg_class'::regclass THEN d.objid
            ELSE COALESCE(def.adrelid, con.conrelid, rew.ev_class, trg.tgrelid, pol.polrelid) END
          LEFT JOIN pg_type typ ON typ.oid = CASE d.classid WHEN 'pg_type'::regclass THEN d.objid ELSE con.contypid END
          WHERE (d.deptype = 'n' OR d.classid = 'pg_class'::regclass AND rel.relispartition)
            AND rel.relkind IS DISTINCT FROM 'f'
            AND (COALESCE(rel.relnamespace, typ.typnamespace) = '#{DUMPED_SCHEMA}'::regnamespace
              OR d.classid IN ('pg_proc'::regclass, 'pg_ts_config'::regclass, 'pg_ts_dict'::regclass)
                AND (pg_identify_object(d.classid, d.objid, 0)).schema = '#{DUMPED_SCHEMA}'
              OR d.classid = 'pg_statistic_ext'::regclass AND EXISTS (
                SELECT 1 FROM pg_statistic_ext s JOIN pg_class t ON t.oid = s.stxrelid
                WHERE s.oid = d.objid AND s.stxnamespace = '#{DUMPED_SCHEMA}'::regnamespace AND t.relnamespace = s.stxnamespace
              ))
          GROUP BY 1, 2, 3
        SQL

        # What is known by a count or a name only. Setting values can be secrets: names only.
        SETTINGS_SQL = <<~SQL.freeze
          WITH acl AS (
            SELECT 'relation' AS kind, 'pg_class'::regclass AS classid, oid AS objid, relacl AS current,
                   acldefault(CASE relkind WHEN 'S' THEN 's'::"char" ELSE 'r'::"char" END, relowner) AS initial
            FROM pg_class WHERE relnamespace = '#{DUMPED_SCHEMA}'::regnamespace
            UNION ALL SELECT 'column', 'pg_class'::regclass, attrelid, attacl, '{}'
            FROM pg_attribute JOIN pg_class c ON c.oid = attrelid
            WHERE relnamespace = '#{DUMPED_SCHEMA}'::regnamespace AND attacl IS NOT NULL
            UNION ALL SELECT 'routine', 'pg_proc'::regclass, oid, proacl, acldefault('f', proowner)
            FROM pg_proc WHERE pronamespace = '#{DUMPED_SCHEMA}'::regnamespace
            UNION ALL SELECT 'type', 'pg_type'::regclass, oid, typacl, acldefault('T', typowner)
            FROM pg_type WHERE typnamespace = '#{DUMPED_SCHEMA}'::regnamespace
            UNION ALL SELECT 'schema', 'pg_namespace'::regclass, n.oid, nspacl, COALESCE(initprivs, acldefault('n', nspowner))
            FROM pg_namespace n
            LEFT JOIN pg_init_privs ON classoid = 'pg_namespace'::regclass AND objoid = n.oid
            WHERE nspname = '#{DUMPED_SCHEMA}'
            UNION ALL SELECT 'large object', 'pg_largeobject'::regclass, oid, lomacl, acldefault('L', lomowner)
            FROM pg_largeobject_metadata
            UNION ALL SELECT 'default privilege', 'pg_default_acl'::regclass, oid, defaclacl, '{}'
            FROM pg_default_acl WHERE defaclnamespace IN (0, '#{DUMPED_SCHEMA}'::regnamespace)
          )
          SELECT 'grant' AS type, kind AS name, count(*) AS count
          FROM acl
          WHERE NOT (current @> initial AND current <@ initial)
            AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = acl.classid AND d.objid = acl.objid AND d.deptype = 'e')
          GROUP BY kind
          UNION ALL
          SELECT 'comment', 'on schema #{DUMPED_SCHEMA}', 1
          FROM pg_description
          WHERE classoid = 'pg_namespace'::regclass AND objoid = '#{DUMPED_SCHEMA}'::regnamespace AND description <> 'standard public schema'
          UNION ALL
          SELECT 'extension dependency', format('of %s %s on %I', i.type, i.identity, e.extname), 1
          FROM pg_depend d
          JOIN pg_extension e ON e.oid = d.refobjid
          LEFT JOIN pg_trigger trg ON d.classid = 'pg_trigger'::regclass AND trg.oid = d.objid
          LEFT JOIN pg_class rel ON rel.oid = CASE d.classid WHEN 'pg_class'::regclass THEN d.objid ELSE trg.tgrelid END
          LEFT JOIN pg_proc pro ON d.classid = 'pg_proc'::regclass AND pro.oid = d.objid
          CROSS JOIN LATERAL pg_identify_object(d.classid, d.objid, 0) i
          WHERE d.deptype = 'x' AND COALESCE(rel.relnamespace, pro.pronamespace) = '#{DUMPED_SCHEMA}'::regnamespace
          UNION ALL
          SELECT 'invalid index', format('%I on %I', ic.relname, t.relname), 1 -- those {Indexes} skips: not partitioned ones
          FROM pg_index i JOIN pg_class ic ON ic.oid = i.indexrelid JOIN pg_class t ON t.oid = i.indrelid
          WHERE NOT i.indisvalid AND ic.relkind = 'i' AND t.relnamespace = '#{DUMPED_SCHEMA}'::regnamespace
            AND NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conindid = ic.oid AND contype IN ('p', 'u', 'x'))
            AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_class'::regclass AND d.objid = t.oid AND d.deptype = 'e')
          UNION ALL
          SELECT 'role', pg_get_userbyid(role), count(*)
          FROM pg_policy JOIN pg_class c ON c.oid = polrelid CROSS JOIN unnest(polroles) role
          WHERE relnamespace = '#{DUMPED_SCHEMA}'::regnamespace AND role >= 16384
          GROUP BY role
          UNION ALL
          SELECT 'tablespace', spcname, count(*)
          FROM pg_class JOIN pg_tablespace s ON s.oid = reltablespace
          WHERE relnamespace = '#{DUMPED_SCHEMA}'::regnamespace
          GROUP BY spcname
          UNION ALL
          SELECT 'security label', provider, count(*) FROM pg_seclabel GROUP BY provider
          UNION ALL
          SELECT 'database setting', split_part(setting, '=', 1) || CASE setrole WHEN 0 THEN '' ELSE ' for role ' || pg_get_userbyid(setrole) END, 1
          FROM pg_db_role_setting CROSS JOIN unnest(setconfig) setting
          WHERE setdatabase = (SELECT oid FROM pg_database WHERE datname = current_database())
        SQL

        private_constant :UNDUMPED_REASONS, :SETTING_REASONS, :SETTING_FIXES, :IDENTITY, :UNDUMPED_CTE, :UNDUMPED_SQL, :NEEDED_SQL, :SETTINGS_SQL

        # Objects that exist and are not in the dump
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] See {BaseAdapter#fetch_undumped_objects}
        def fetch_undumped_objects(connection)
          undumped = connection.select_all(UNDUMPED_SQL).to_a
          needed = undumped.any? ? connection.select_all(NEEDED_SQL).to_h { |row| [row.values_at(*IDENTITY), row['needed_by']] } : {}
          undumped.each { |row| row['needed_by'] = needed[row.values_at(*IDENTITY)] }
          other_schemas, objects = undumped.partition { |row| row['schema'] }

          objects = undumped_schemas(other_schemas) + objects.map { |row| undumped_object(row) } + undumped_settings(connection)
          objects.sort_by { |object| object.values_at(:type, :name) }
        end

        private

        # @param rows [Array<Hash>] Rows of UNDUMPED_SQL in other schemas, one per schema and type
        # @return [Array<Hash>] One hash per schema
        def undumped_schemas(rows)
          rows.group_by { |row| row['schema'] }.map do |schema, types|
            contents = types.reject { |row| row['type'] == 'schema' }
            { type: 'schema', name: schema,
              reason: "only schema #{DUMPED_SCHEMA} is dumped; it has #{counts(contents, 'type').presence || 'no objects'}",
              error: needed_error(types.filter_map { |row| row['needed_by'] }.min) }.compact
          end
        end

        def undumped_object(row)
          { type: row['type'], name: row['name'], reason: UNDUMPED_REASONS.fetch(row['type'], 'not supported'),
            error: needed_error(row['needed_by']) }.compact
        end

        def needed_error(object)
          "The dump does not load into an empty database: #{object} needs it" if object
        end

        def undumped_settings(connection)
          rows = connection.select_all(SETTINGS_SQL).group_by { |row| row['type'] }
          grants = rows.delete('grant')

          settings = rows.values.flatten.map do |row|
            { type: row['type'], name: row['name'], reason: format(SETTING_REASONS.fetch(row['type']), count: row['count']),
              fix: SETTING_FIXES[row['type']] }.compact
          end
          settings << { type: 'grants', name: "on #{counts(grants, 'name')}", reason: 'roles belong to the server' } if grants
          settings
        end

        # @return [String] For example "2 tables, 1 view"
        def counts(rows, noun)
          rows.sort_by { |row| row[noun] }.map { |row| "#{row['count']} #{row[noun].pluralize(row['count'])}" }.join(', ')
        end
      end
    end
  end
end
