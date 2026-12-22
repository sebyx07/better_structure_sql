# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates CREATE RULE statements, with the firing mode and comment of the rule
    class RuleGenerator < Base
      # @param rule [Hash] Rule metadata with the CREATE RULE statement of pg_get_ruledef as :definition
      # @return [String] SQL statements
      def generate(rule)
        table = "#{quote_identifier(rule.fetch(:schema))}.#{quote_identifier(rule.fetch(:table))}"
        name = quote_identifier(rule.fetch(:name))
        mode = rule.fetch(:enabled)

        statements = [rule.fetch(:definition)]
        statements << "ALTER TABLE ONLY #{table} #{TriggerGenerator::FIRING_MODES.fetch(mode)} RULE #{name};" unless mode == 'O'
        statements << "COMMENT ON RULE #{name} ON #{table} IS '#{rule[:comment].gsub("'", "''")}';" if rule[:comment] && config.include_comments
        statements.join("\n")
      end
    end
  end
end
