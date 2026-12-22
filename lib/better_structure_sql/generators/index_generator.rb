# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates CREATE INDEX statements
    class IndexGenerator < Base
      # Generates the statements that create an index
      #
      # @param index [Hash] Index metadata with :name, :definition (CREATE INDEX statement) and optional
      #   :statistics_targets (key position => target) and :partitions (indexes to create and attach;
      #   one a constraint creates has no :definition)
      # @return [String] SQL statement(s)
      def generate(index)
        name = quote_identifier(index[:name])
        statements = [create_statement(index)]
        index[:statistics_targets]&.each do |position, target|
          statements << "ALTER INDEX #{name} ALTER COLUMN #{position} SET STATISTICS #{target};"
        end
        index[:partitions]&.each do |partition|
          statements << generate(partition) if partition[:definition]
          statements << "ALTER INDEX #{name} ATTACH PARTITION #{quote_identifier(partition[:name])};"
        end
        statements.join("\n")
      end

      private

      def create_statement(index)
        definition = index.fetch(:definition)
        # MySQL has no COMMENT ON: the comment is part of the statement
        definition = adapter.without_comments(definition) if dialect == :mysql && !config.include_comments
        definition.end_with?(';') ? definition : "#{definition};"
      end
    end
  end
end
