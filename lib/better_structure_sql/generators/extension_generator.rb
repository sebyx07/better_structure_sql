# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates CREATE EXTENSION statements for PostgreSQL
    class ExtensionGenerator < Base
      # Generates CREATE EXTENSION or PRAGMA statement
      #
      # Extensions installed outside 'public' also get a CREATE SCHEMA IF NOT EXISTS,
      # since WITH SCHEMA requires the schema to exist. pg_catalog always does, and
      # CREATE SCHEMA rejects its name.
      #
      # @param extension [Hash] Extension metadata with :quoted_name and :schema, or :sql
      # @return [String] SQL statement
      def generate(extension)
        # Handle SQLite PRAGMAs (which are stored as "extensions")
        return extension[:sql] if extension[:sql]

        create = "CREATE EXTENSION IF NOT EXISTS #{extension.fetch(:quoted_name)}"
        return "#{create};" if extension[:schema] == 'public'

        schema = quote_identifier(extension[:schema])
        create = "#{create} WITH SCHEMA #{schema};"
        extension[:schema] == 'pg_catalog' ? create : "CREATE SCHEMA IF NOT EXISTS #{schema};\n#{create}"
      end
    end
  end
end
