# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates CREATE TRIGGER statements
    #
    # Supports BEFORE, AFTER, INSTEAD OF triggers with row/statement timing.
    class TriggerGenerator < Base
      FIRING_MODES = { 'A' => 'ENABLE ALWAYS', 'R' => 'ENABLE REPLICA', 'D' => 'DISABLE', 'O' => 'ENABLE' }.freeze

      # Generates CREATE TRIGGER statement
      #
      # @param trigger [Hash] Trigger metadata
      # @return [String] SQL statement
      def generate(trigger)
        return firing_mode_statement(trigger) if trigger[:inherited]

        # PostgreSQL's pg_get_triggerdef returns complete CREATE TRIGGER statement
        # MySQL SHOW CREATE TRIGGER also returns complete statement
        if trigger[:definition]
          definition = trigger[:definition].strip

          # Strip DEFINER clause for MySQL triggers for portability
          definition = definition.gsub(/CREATE DEFINER=`[^`]+`@`[^`]+`/, 'CREATE') if definition.include?('CREATE DEFINER')

          # Ensure ends with semicolon for structure.sql
          definition += ';' unless definition.end_with?(';')
          return with_firing_mode(definition, trigger)
        end

        # For MySQL/SQLite, generate CREATE TRIGGER from components
        timing = trigger[:timing] || 'AFTER'
        event = trigger[:event] || 'INSERT'
        table_name = quote_identifier(trigger[:table_name])
        trigger_name = quote_identifier(trigger[:name])
        statement = trigger[:statement] || trigger[:body] || ''

        <<~SQL.strip
          CREATE TRIGGER #{trigger_name}
          #{timing} #{event} ON #{table_name}
          FOR EACH ROW
          BEGIN
            #{statement}
          END;
        SQL
      end

      private

      def with_firing_mode(definition, trigger)
        return definition if trigger[:enabled].nil? || trigger[:enabled] == 'O'

        "#{definition}\n#{firing_mode_statement(trigger)}"
      end

      def firing_mode_statement(trigger)
        action = FIRING_MODES.fetch(trigger[:enabled])
        table_name = "#{quote_identifier(trigger.fetch(:schema))}.#{quote_identifier(trigger.fetch(:table_name))}"
        trigger_name = quote_identifier(trigger[:name])
        "ALTER TABLE ONLY #{table_name} #{action} TRIGGER #{trigger_name};"
      end
    end
  end
end
