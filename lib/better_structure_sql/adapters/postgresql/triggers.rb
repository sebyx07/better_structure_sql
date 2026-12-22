# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Triggers and their firing modes
      module Triggers
        # Fetch all user triggers from the database
        #
        # The parent recreates partition clones; only non-origin clones need mode-only statements.
        # Foreign tables are not dumped, and CREATE EXTENSION recreates its tables with their triggers.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of trigger hashes with :schema, :name, :table_name, :definition, :enabled, :inherited, :level
        def fetch_triggers(connection)
          query = <<~SQL.squish
            WITH RECURSIVE trigger_metadata AS (
              SELECT t.oid, t.tgname, t.tgrelid, t.tgenabled, false AS inherited
              FROM pg_trigger t
              WHERE NOT t.tgisinternal AND NOT EXISTS (
                SELECT 1 FROM pg_depend d
                WHERE d.classid = 'pg_trigger'::regclass AND d.objid = t.oid AND d.deptype IN ('e', 'P')
              )
              UNION ALL
              SELECT child.oid, child.tgname, child.tgrelid, child.tgenabled, true AS inherited
              FROM trigger_metadata parent
              JOIN pg_depend d ON d.refclassid = 'pg_trigger'::regclass AND d.refobjid = parent.oid
                AND d.classid = 'pg_trigger'::regclass AND d.deptype = 'P'
              JOIN pg_trigger child ON child.oid = d.objid
            )
            SELECT
              n.nspname as schema,
              t.tgname as name,
              c.relname as table_name,
              pg_get_triggerdef(t.oid) as definition,
              t.tgenabled as enabled,
              t.inherited
            FROM trigger_metadata t
            JOIN pg_class c ON c.oid = t.tgrelid
            JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname = '#{DUMPED_SCHEMA}'
              AND c.relkind <> 'f'
              AND #{not_extension_member('c.oid')}
              AND (NOT t.inherited OR t.tgenabled <> 'O')
            ORDER BY t.inherited, c.relname, t.tgname
          SQL

          connection.select_all(query).map do |row|
            {
              schema: row['schema'],
              name: row['name'],
              table_name: row['table_name'],
              definition: stable_sql(row['definition']),
              enabled: row['enabled'],
              inherited: row['inherited'],
              level: row['inherited'] ? 1 : 0 # a clone exists once its parent's trigger was created
            }
          end
        end
      end
    end
  end
end
