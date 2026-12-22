# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates the row level security of a table: ENABLE / FORCE ROW LEVEL SECURITY, then CREATE POLICY
    #
    # Roles belong to the server, not to the schema: the dump names them but does not create them.
    # Where one is missing, CREATE POLICY fails and so does the load; the role has to be created first.
    # A policy is never skipped or widened to PUBLIC instead, since that would change who sees which
    # rows without anyone noticing. ENABLE comes first for the same reason: a client that carries on
    # after the error (psql without ON_ERROR_STOP) is left with a table that shows too little, not too much.
    #
    # Tables are schema-qualified so a temporary table of the same name cannot take their place.
    class PolicyGenerator < Base
      # Roles of a policy that applies to everyone, the default of CREATE POLICY
      PUBLIC_ROLES = ['public'].freeze

      # @param security [Hash] Row level security of a table: :schema, :table, :enabled, :forced, :policies
      # @return [String] SQL statements
      def generate(security)
        table = "#{quote_identifier(security.fetch(:schema))}.#{quote_identifier(security.fetch(:table))}"
        statements = []
        statements << "ALTER TABLE #{table} ENABLE ROW LEVEL SECURITY;" if security.fetch(:enabled)
        statements << "ALTER TABLE #{table} FORCE ROW LEVEL SECURITY;" if security.fetch(:forced)
        security.fetch(:policies).each do |policy|
          statements << policy_statement(table, policy)
          statements << comment_statement(table, policy) if policy[:comment] && config.include_comments
        end
        statements.join("\n")
      end

      private

      def policy_statement(table, policy)
        roles = policy.fetch(:roles)
        header = ["CREATE POLICY #{quote_identifier(policy.fetch(:name))} ON #{table}"]
        header << 'AS RESTRICTIVE' unless policy.fetch(:permissive)
        header << "FOR #{policy.fetch(:command)}" unless policy.fetch(:command) == 'ALL'
        header << "TO #{quote_identifier_list(roles)}" unless roles == PUBLIC_ROLES

        lines = [header.join(' ')]
        lines << "  USING (#{policy[:using]})" if policy[:using]
        lines << "  WITH CHECK (#{policy[:check]})" if policy[:check]
        "#{lines.join("\n")};"
      end

      def comment_statement(table, policy)
        "COMMENT ON POLICY #{quote_identifier(policy[:name])} ON #{table} IS '#{policy[:comment].gsub("'", "''")}';"
      end
    end
  end
end
