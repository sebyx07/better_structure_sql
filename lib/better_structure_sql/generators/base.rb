# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Base class for all SQL generators
    #
    # Provides common functionality for generating SQL statements
    # from database object metadata.
    class Base
      # Schemas whose objects are referenced without a schema prefix
      DEFAULT_SCHEMAS = %w[public main].freeze

      attr_reader :config, :adapter

      # @param config [Configuration]
      # @param adapter [Adapters::BaseAdapter] Adapter of the dumped database
      def initialize(config, adapter)
        @config = config
        @adapter = adapter
      end

      # Generates SQL for a database object
      #
      # @param object [Hash] Object metadata from introspection
      # @return [String] SQL statement
      # @raise [NotImplementedError] Must be implemented by subclasses
      def generate(object)
        raise NotImplementedError, 'Subclasses must implement #generate'
      end

      private

      # Indent one clause of a statement
      #
      # Only its first line: a clause that spans lines does so inside a string literal, where
      # more spaces would change the value.
      #
      # @param text [String] Clause to indent
      # @param level [Integer] Indentation level (default: 1)
      # @return [String] Indented clause
      def indent(text, level = 1)
        "#{' ' * (config.indent_size * level)}#{text}"
      end

      # Quote an identifier the way the dumped database does
      #
      # @param identifier [String] Database identifier (table, column, index name)
      # @return [String] Quoted identifier, with embedded quote characters doubled
      def quote_identifier(identifier)
        return identifier if identifier.nil?

        adapter.quote_identifier(identifier)
      end

      # Quote a list of identifiers (e.g. the columns of a composite key)
      #
      # @param identifiers [Array<String>] Identifiers in order
      # @return [String] Comma-separated quoted identifiers
      def quote_identifier_list(identifiers)
        identifiers.map { |identifier| quote_identifier(identifier) }.join(', ')
      end

      # Quote a possibly schema-qualified identifier
      #
      # The schema is omitted for default schemas (PostgreSQL 'public', SQLite 'main').
      #
      # @param schema [String, nil] Schema name
      # @param name [String] Object name
      # @return [String] Quoted, optionally schema-qualified identifier
      def qualified_identifier(schema, name)
        return quote_identifier(name) if schema.nil? || DEFAULT_SCHEMAS.include?(schema)

        "#{quote_identifier(schema)}.#{quote_identifier(name)}"
      end

      # @return [Symbol] :postgresql, :mysql or :sqlite
      def dialect
        adapter.dialect
      end
    end
  end
end
