# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Row level security and its policies
      module Policies
        # pg_policy.polcmd => command of CREATE POLICY
        POLICY_COMMANDS = { '*' => 'ALL', 'r' => 'SELECT', 'a' => 'INSERT', 'w' => 'UPDATE', 'd' => 'DELETE' }.freeze

        private_constant :POLICY_COMMANDS

        # Fetch row level security of every table that has it enabled, forced or has a policy
        #
        # A partition does not inherit the setting or the policies of its parent, so both are
        # listed on their own. Tables of an extension count too: CREATE EXTENSION brings the
        # table back, but not the row filtering that was added to it.
        #
        # Roles are names, 'public' being PUBLIC: no role can have that name. PostgreSQL resolves
        # CURRENT_USER when the policy is created, so it is never among them. A role that is gone
        # from the catalog keeps the placeholder of pg_get_userbyid, which no database can load:
        # dropping it from the list could open the policy to PUBLIC.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of hashes with :schema, :table, :enabled, :forced and :policies
        #   (:name, :permissive, :command, :roles, :using, :check, :comment), sorted by name
        def fetch_policies(connection)
          query = <<~SQL.squish
            SELECT
              n.nspname AS schema_name,
              c.relname AS table_name,
              c.relrowsecurity AS enabled,
              c.relforcerowsecurity AS forced,
              p.polname AS name,
              p.polpermissive AS permissive,
              p.polcmd AS command,
              (
                SELECT json_agg(CASE role.oid WHEN 0 THEN 'public' ELSE pg_get_userbyid(role.oid) END)
                FROM unnest(p.polroles) AS role(oid)
              ) AS roles,
              pg_get_expr(p.polqual, p.polrelid) AS using_expression,
              pg_get_expr(p.polwithcheck, p.polrelid) AS check_expression,
              d.description AS comment
            FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            LEFT JOIN pg_policy p ON p.polrelid = c.oid
            LEFT JOIN pg_description d ON d.objoid = p.oid AND d.classoid = 'pg_policy'::regclass
            WHERE n.nspname = '#{DUMPED_SCHEMA}'
              AND (c.relrowsecurity OR c.relforcerowsecurity OR p.oid IS NOT NULL)
            ORDER BY c.relname, p.polname
          SQL

          connection.select_all(query).group_by { |row| row['table_name'] }.map do |table, rows|
            {
              schema: rows.first['schema_name'],
              table:,
              enabled: rows.first['enabled'],
              forced: rows.first['forced'],
              policies: rows.select { |row| row['name'] }.map { |row| build_policy(row) }
            }
          end
        end

        private

        # @param row [Hash] Row of the policies query
        # @return [Hash] Policy metadata
        def build_policy(row)
          {
            name: row['name'],
            permissive: row['permissive'],
            command: POLICY_COMMANDS.fetch(row['command']),
            roles: JSON.parse(row['roles']).uniq.sort,
            using: stable_sql(row['using_expression']),
            check: stable_sql(row['check_expression']),
            comment: row['comment']
          }
        end
      end
    end
  end
end
