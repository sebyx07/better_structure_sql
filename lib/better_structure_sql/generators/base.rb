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
      # @param adapter [Adapters::BaseAdapter, nil] Adapter of the dumped database; without one,
      #   identifiers get standard SQL double quotes
      def initialize(config = BetterStructureSql.configuration, adapter = nil)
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

      # Indent text by specified level
      #
      # @param text [String] Text to indent
      # @param level [Integer] Indentation level (default: 1)
      # @return [String] Indented text
      def indent(text, level = 1)
        spaces = ' ' * (config.indent_size * level)
        text.split("\n").map { |line| "#{spaces}#{line}" }.join("\n")
      end

      # Quote an identifier the way the dumped database does
      #
      # @param identifier [String] Database identifier (table, column, index name)
      # @return [String] Quoted identifier, with embedded quote characters doubled
      def quote_identifier(identifier)
        return identifier if identifier.nil?
        return adapter.quote_identifier(identifier) if adapter

        "\"#{identifier.to_s.gsub('"', '""')}\""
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

      # @return [Symbol, nil] :postgresql, :mysql, :sqlite, or nil when used without an adapter
      def dialect
        adapter&.dialect
      end
    end
  end
end
