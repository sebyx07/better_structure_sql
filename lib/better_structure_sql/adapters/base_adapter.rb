# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    # Base adapter class defining the interface contract for database-specific adapters.
    #
    # All concrete adapters must inherit from this class and implement the abstract methods.
    # This class provides the foundation for database introspection and SQL generation across
    # different database systems (PostgreSQL, MySQL, SQLite).
    #
    # @abstract Subclasses must implement all abstract methods
    class BaseAdapter
      # @return [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      attr_reader :connection

      # Initialize a new adapter instance
      #
      # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      def initialize(connection)
        @connection = connection
      end

      # Database family, for the few places whose SQL depends on it
      #
      # @return [Symbol] :postgresql, :mysql or :sqlite
      # @raise [NotImplementedError] If not implemented by subclass
      def dialect
        raise NotImplementedError, "#{self.class} must implement #dialect"
      end

      # Character that quotes identifiers
      #
      # @return [String]
      def identifier_quote = '"'

      # Quote an identifier, doubling embedded quote characters
      #
      # @param name [String, Symbol] Table, column, index, ... name
      # @return [String] Quoted identifier
      def quote_identifier(name)
        name = name.to_s
        name = name.gsub(identifier_quote, identifier_quote * 2) if name.include?(identifier_quote)
        "#{identifier_quote}#{name}#{identifier_quote}"
      end

      # Runs the introspection of one dump in a session whose settings cannot change its output
      #
      # @param _connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @param _search_path [String] Search path the dump is loaded with
      # @yield Introspection
      # @return [Object] Result of the block
      def with_dump_session(_connection, _search_path) = yield

      # Statements that open a dump
      #
      # @return [String, nil] SQL statements or nil when the database needs none
      def dump_header = nil

      # Statement that sets the search path
      #
      # @param _search_path [String] Configured search path
      # @return [String, nil] SQL statement or nil when the database has no search path
      def search_path_statement(_search_path) = nil

      # Statements written before the tables of a single-file dump
      #
      # @return [String, nil]
      def tables_preamble = nil

      # Whether CREATE TABLE carries the indexes, so the dump has no index section
      #
      # @return [Boolean]
      def inline_indexes? = false

      # Whether CREATE TABLE carries the foreign keys, so the dump has no foreign key section
      #
      # @return [Boolean]
      def inline_foreign_keys? = false

      # Introspection every adapter implements

      # Fetch tables with columns and constraints
      #
      # On PostgreSQL a column that creates its own sequence has a :serial type next to its :type and :default.
      # That sequence is not in {#fetch_sequences}.
      #
      # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Array of table hashes with :name, :schema, :columns, :primary_key, :constraints
      # @raise [NotImplementedError] If not implemented by subclass
      def fetch_tables(connection)
        raise NotImplementedError, "#{self.class} must implement #fetch_tables"
      end

      # Fetch indexes
      #
      # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Array of index hashes with :name, :table, :definition
      # @raise [NotImplementedError] If not implemented by subclass
      def fetch_indexes(connection)
        raise NotImplementedError, "#{self.class} must implement #fetch_indexes"
      end

      # Fetch foreign keys
      #
      # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Array of foreign key hashes with :table, :name and either :definition or
      #   :columns, :foreign_table, :foreign_columns, :on_update, :on_delete
      # @raise [NotImplementedError] If not implemented by subclass
      def fetch_foreign_keys(connection)
        raise NotImplementedError, "#{self.class} must implement #fetch_foreign_keys"
      end

      # Fetch views
      #
      # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Array of view hashes with :schema, :name, :definition
      # @raise [NotImplementedError] If not implemented by subclass
      def fetch_views(connection)
        raise NotImplementedError, "#{self.class} must implement #fetch_views"
      end

      # Fetch triggers
      #
      # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Array of trigger hashes with :schema, :name, :table_name, :definition
      # @raise [NotImplementedError] If not implemented by subclass
      def fetch_triggers(connection)
        raise NotImplementedError, "#{self.class} must implement #fetch_triggers"
      end

      # Introspection of objects only some databases have: empty unless the adapter overrides it

      # @param _connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Array of extension hashes with :name, :version, :schema
      def fetch_extensions(_connection) = []

      # @param _connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Array of type hashes with :name, :type, :schema, and type-specific attributes
      def fetch_custom_types(_connection) = []

      # @param _connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Array of materialized view hashes with :schema, :name, :definition, :indexes
      def fetch_materialized_views(_connection) = []

      # @param _connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Array of function hashes with :schema, :name, :definition
      def fetch_functions(_connection) = []

      # @param _connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Array of sequence hashes with :name, :schema, :start_value, :increment
      def fetch_sequences(_connection) = []

      # @param _connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Collations of the dumped schema, for CollationGenerator
      def fetch_collations(_connection) = []

      # @param _connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Text search dictionaries and configurations in creation order, for TextSearchGenerator
      def fetch_text_search_objects(_connection) = []

      # @param _connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Extended statistics with :table, for StatisticsGenerator
      def fetch_statistics(_connection) = []

      # @param _connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Table settings that need indexes to exist, with :table, for TableSettingGenerator
      def fetch_table_settings(_connection) = []

      # @param _connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Rewrite rules with :table, for RuleGenerator
      def fetch_rules(_connection) = []

      # @param _connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Row level security per table with :table, for PolicyGenerator
      def fetch_policies(_connection) = []

      # @param _connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Scheduled events with :name, for EventGenerator
      def fetch_events(_connection) = []

      # @param _connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Comments in dump order with :object_type, :object_name, :signature, :parent,
      #   :parent_type and :comment, for CommentGenerator
      def fetch_comments(_connection) = []

      # Objects that exist and are not in the dump, for {Doctor}
      #
      # @param _connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Hashes with :type, :name, :reason, optionally :error (why the dump does not
      #   work because of the object) and :fix (what to do, when that is not to create the object elsewhere)
      def fetch_undumped_objects(_connection) = []

      # Kinds of objects the server hides from the account of the connection, for {Doctor}
      #
      # @param _connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Hash<String, String>] Kind of object => privilege that shows it
      def fetch_hidden_kinds(_connection) = {}

      # Dependencies between relations, routines and custom types, for {CreationOrder}
      #
      # @param _connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Hash<String, Array<String>>] CreationOrder key => keys it depends on; empty keeps the fixed order
      def fetch_dependencies(_connection) = {}

      # Capabilities

      # @return [Boolean]
      def supports_extensions? = false

      # @return [Boolean]
      def supports_materialized_views? = false

      # @return [Boolean] Whether enums, composites or ranges exist as objects of their own
      def supports_custom_types? = false

      # @return [Boolean]
      def supports_domains? = false

      # @return [Boolean] Whether stored functions or procedures exist
      def supports_functions? = false

      # @return [Boolean]
      def supports_triggers? = false

      # @return [Boolean]
      def supports_sequences? = false

      # @return [Boolean]
      def supports_comments? = false

      # @return [Boolean] Whether tables can have row level security policies
      def supports_policies? = false

      # @return [Boolean]
      def supports_rules? = false

      # @return [Boolean] Whether the server runs scheduled events
      def supports_events? = false

      # Version detection

      # Detect the database version
      #
      # @return [String] Normalized version string (e.g., "14.5" for PostgreSQL 14.5)
      # @raise [NotImplementedError] If not implemented by subclass
      def database_version
        raise NotImplementedError, "#{self.class} must implement #database_version"
      end

      # Parse version string from database
      #
      # @param version_string [String] Raw version string from database
      # @return [String] Normalized version (e.g., "14.5")
      # @raise [NotImplementedError] If not implemented by subclass
      def parse_version(version_string)
        raise NotImplementedError, "#{self.class} must implement #parse_version"
      end

      # Utility methods for version comparison

      # Compare two version strings
      #
      # @param version1 [String] First version to compare
      # @param version2 [String] Second version to compare
      # @return [Integer] -1 if version1 < version2, 0 if equal, 1 if version1 > version2
      def compare_versions(version1, version2)
        v1_parts = version1.split('.').map(&:to_i)
        v2_parts = version2.split('.').map(&:to_i)

        [v1_parts.length, v2_parts.length].max.times do |i|
          v1 = v1_parts[i] || 0
          v2 = v2_parts[i] || 0

          return -1 if v1 < v2
          return 1 if v1 > v2
        end

        0
      end

      # Check if version meets minimum requirement
      #
      # @param current_version [String] Current database version
      # @param required_version [String] Required minimum version
      # @return [Boolean] True if current version is greater than or equal to required version
      def version_at_least?(current_version, required_version)
        compare_versions(current_version, required_version) >= 0
      end
    end
  end
end
