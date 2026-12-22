# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates ALTER TABLE statements for settings that need the table and its indexes to exist
    class TableSettingGenerator < Base
      # @param setting [Hash] :table and one of :constraint, :replica_identity (with :index), :cluster_index
      # @return [String] ALTER TABLE statement
      def generate(setting)
        table = quote_identifier(setting.fetch(:table))
        return "ALTER TABLE #{table} CLUSTER ON #{quote_identifier(setting[:cluster_index])};" if setting[:cluster_index]

        if (constraint = setting[:constraint])
          return "ALTER TABLE #{table} ADD CONSTRAINT #{quote_identifier(constraint[:name])} #{constraint[:definition]};"
        end

        identity = [setting.fetch(:replica_identity), (quote_identifier(setting[:index]) if setting[:index])].compact.join(' ')
        "ALTER TABLE ONLY #{table} REPLICA IDENTITY #{identity};"
      end
    end
  end
end
