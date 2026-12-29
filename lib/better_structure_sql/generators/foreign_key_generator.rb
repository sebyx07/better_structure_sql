# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates ALTER TABLE ADD CONSTRAINT for foreign keys
    class ForeignKeyGenerator < Base
      # Generates ALTER TABLE ADD CONSTRAINT for foreign key
      #
      # @param foreign_key [Hash] Foreign key metadata with :table, :name, :definition (columns, referenced
      #   table, MATCH, actions, DEFERRABLE, NOT VALID)
      # @return [String] SQL statement
      def generate(foreign_key)
        "ALTER TABLE #{quote_identifier(foreign_key[:table])} " \
          "ADD CONSTRAINT #{quote_identifier(foreign_key[:name])} #{foreign_key[:definition]};"
      end
    end
  end
end
