# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates ALTER TABLE statements for settings that need the table and its indexes to exist
    class TableSettingGenerator < Base
      # @param setting [Hash] :table and one of :constraint, :replica_identity (with :index), :cluster_index,
      #   :statistics_targets (:index, :position and :target of each)
      # @return [String] ALTER TABLE statement, or ALTER INDEX statements
      def generate(setting)
        return setting[:statistics_targets].map { |target| statistics_target(target) }.join("\n") if setting[:statistics_targets]

        table = quote_identifier(setting.fetch(:table))
        return "ALTER TABLE #{table} CLUSTER ON #{quote_identifier(setting[:cluster_index])};" if setting[:cluster_index]

        if (constraint = setting[:constraint])
          return "ALTER TABLE #{table} ADD CONSTRAINT #{quote_identifier(constraint[:name])} #{constraint[:definition]};"
        end

        identity = [setting.fetch(:replica_identity), (quote_identifier(setting[:index]) if setting[:index])].compact.join(' ')
        "ALTER TABLE ONLY #{table} REPLICA IDENTITY #{identity};"
      end

      private

      def statistics_target(target)
        "ALTER INDEX #{quote_identifier(target[:index])} ALTER COLUMN #{target[:position]} SET STATISTICS #{target[:target]};"
      end
    end
  end
end
