# frozen_string_literal: true

require_relative 'query_log_tags'
require_relative 'mysql/catalog'
require_relative 'mysql/session'
require_relative 'mysql/table_definition'
require_relative 'mysql/columns'
require_relative 'mysql/tables'
require_relative 'mysql/indexes'
require_relative 'mysql/foreign_keys'
require_relative 'mysql/sequences'
require_relative 'mysql/stored_code'
require_relative 'mysql/view_query'
require_relative 'mysql/views'
require_relative 'mysql/routines'
require_relative 'mysql/triggers'
require_relative 'mysql/events'
require_relative 'mysql/coverage'

module BetterStructureSql
  module Adapters
    # MySQL adapter implementing introspection via information_schema and SHOW CREATE.
    #
    # Works with both the mysql2 and trilogy drivers (queries go through
    # ActiveRecord's select_rows, never driver-specific result objects) and
    # with MariaDB servers.
    #
    # Column defaults, CHECK constraint definitions and index definitions are
    # returned as ready-to-use SQL fragments, matching the PostgreSQL adapter contract.
    class MysqlAdapter < BaseAdapter
      include Mysql::Catalog
      include Mysql::Session
      include Mysql::Columns
      include Mysql::Tables
      include Mysql::Indexes
      include Mysql::ForeignKeys
      include Mysql::Sequences
      include Mysql::StoredCode
      include Mysql::Views
      include Mysql::Routines
      include Mysql::Triggers
      include Mysql::Events
      include Mysql::Coverage

      # @return [Symbol]
      def dialect = :mysql

      # @return [String]
      def identifier_quote = '`'

      # @return [Boolean]
      def inline_indexes? = true

      # @return [Boolean]
      def inline_foreign_keys? = true

      # @return [String] SET statements the rest of the dump counts on
      def dump_header
        [*stored_code_settings(connection), *foreign_key_settings(connection)].join("\n")
      end

      # @return [Boolean]
      def supports_functions? = true

      # @return [Boolean]
      def supports_triggers? = true

      # @return [Boolean]
      def supports_events? = true

      # Indicates whether MySQL supports check constraints
      #
      # @return [Boolean] True for MySQL 8.0.16+ and MariaDB 10.2+
      def supports_check_constraints?
        version_at_least?(database_version, mariadb? ? '10.2' : '8.0.16')
      end

      # Indicates whether the server is MariaDB rather than Oracle MySQL
      #
      # @return [Boolean] True when VERSION() reports a MariaDB server
      def mariadb?
        server_version.include?('MariaDB')
      end

      # Get the current MySQL database version
      #
      # @return [String] Normalized version string (e.g., "8.0.35")
      def database_version
        @database_version ||= parse_version(server_version)
      end

      # Parse MySQL version string into normalized format
      #
      # @param version_string [String] Raw version string from MySQL (e.g., "8.0.35" or "5.7.44-log")
      # @return [String] Normalized version (e.g., "8.0.35") or "unknown" if parsing fails
      def parse_version(version_string)
        version_string[/(\d+\.\d+\.\d+)/, 1] || 'unknown'
      end

      private

      # Raw VERSION() string, e.g. "8.0.35" or "11.4.2-MariaDB-ubu2404"
      #
      # @return [String]
      def server_version
        @server_version ||= connection.select_value('SELECT VERSION()')
      end
    end
  end
end
