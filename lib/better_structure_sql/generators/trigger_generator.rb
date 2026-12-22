# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates CREATE TRIGGER statements
    #
    # The database deparses the trigger; PostgreSQL's firing modes need a statement of their own.
    class TriggerGenerator < Base
      FIRING_MODES = { 'A' => 'ENABLE ALWAYS', 'R' => 'ENABLE REPLICA', 'D' => 'DISABLE', 'O' => 'ENABLE' }.freeze

      # Generates CREATE TRIGGER statement
      #
      # @param trigger [Hash] Trigger metadata
      # @return [String] SQL statement
      def generate(trigger)
        return firing_mode_statement(trigger) if trigger[:inherited]

        # pg_get_triggerdef and sqlite_master leave the terminator out; MySQL definitions arrive complete
        definition = trigger[:definition].strip
        definition += ';' unless definition.end_with?(';')
        with_firing_mode(definition, trigger)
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
