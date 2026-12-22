# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates CREATE STATISTICS statements for extended statistics
    class StatisticsGenerator < Base
      # @param statistics [Hash] Statistics metadata with :name, :definition and optional :target, :comment
      # @return [String] SQL statement(s)
      def generate(statistics)
        name = quote_identifier(statistics[:name])
        statements = ["#{statistics.fetch(:definition)};"]
        statements << "ALTER STATISTICS #{name} SET STATISTICS #{statistics[:target]};" if statistics[:target]
        statements << "COMMENT ON STATISTICS #{name} IS '#{statistics[:comment].gsub("'", "''")}';" if statistics[:comment] && config.include_comments
        statements.join("\n")
      end
    end
  end
end
