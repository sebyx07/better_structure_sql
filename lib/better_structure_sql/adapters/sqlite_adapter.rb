# frozen_string_literal: true

require_relative 'sqlite/sql_scanner'
require_relative 'sqlite/pragmas'
require_relative 'sqlite/tables'
require_relative 'sqlite/indexes'
require_relative 'sqlite/foreign_keys'
require_relative 'sqlite/views'
require_relative 'sqlite/triggers'
require_relative 'sqlite/coverage'
require_relative 'query_log_tags'

module BetterStructureSql
  module Adapters
    # SQLite adapter implementing introspection via sqlite_master and PRAGMA statements
    #
    # Tables, indexes and views carry their original CREATE statements from
    # sqlite_master, the only lossless record of SQLite DDL (AUTOINCREMENT,
    # WITHOUT ROWID, STRICT, inline foreign keys, partial/expression indexes).
    class SqliteAdapter < BaseAdapter
      include Sqlite::SqlScanner
      include Sqlite::Pragmas
      include Sqlite::Tables
      include Sqlite::Indexes
      include Sqlite::ForeignKeys
      include Sqlite::Views
      include Sqlite::Triggers
      include Sqlite::Coverage

      # @return [Symbol]
      def dialect = :sqlite

      # @return [String] PRAGMA statements the dump needs while it loads
      def dump_header
        "PRAGMA foreign_keys = ON;\nPRAGMA defer_foreign_keys = ON;"
      end

      # @return [Boolean] SQLite foreign keys are part of CREATE TABLE
      def inline_foreign_keys? = true

      # @return [Boolean]
      def supports_triggers? = true

      # @return [Boolean]
      def supports_check_constraints? = true

      # Get the current SQLite database version
      #
      # @return [String] Normalized version string (e.g., "3.45.1")
      def database_version
        @database_version ||= parse_version(connection.select_value('SELECT sqlite_version()'))
      end

      # Parse SQLite version string into normalized format
      #
      # @param version_string [String] Raw version string from SQLite (e.g., "3.45.1")
      # @return [String] Normalized version (e.g., "3.45.1") or "unknown" if parsing fails
      def parse_version(version_string)
        version_string[/(\d+\.\d+\.\d+)/, 1] || 'unknown'
      end
    end
  end
end
