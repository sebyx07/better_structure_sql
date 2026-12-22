# frozen_string_literal: true

require_relative 'postgresql/catalog'
require_relative 'postgresql/deparse'
require_relative 'postgresql/session'
require_relative 'postgresql/dependencies'
require_relative 'postgresql/extensions'
require_relative 'postgresql/collations'
require_relative 'postgresql/types'
require_relative 'postgresql/text_search'
require_relative 'postgresql/functions'
require_relative 'postgresql/sequences'
require_relative 'postgresql/columns'
require_relative 'postgresql/constraints'
require_relative 'postgresql/tables'
require_relative 'postgresql/table_settings'
require_relative 'postgresql/indexes'
require_relative 'postgresql/statistics'
require_relative 'postgresql/foreign_keys'
require_relative 'postgresql/views'
require_relative 'postgresql/triggers'
require_relative 'postgresql/rules'
require_relative 'postgresql/policies'
require_relative 'postgresql/comments'
require_relative 'postgresql/coverage'

module BetterStructureSql
  module Adapters
    # PostgreSQL adapter
    #
    # Introspection reads pg_catalog directly and relies on PostgreSQL's own deparse
    # functions (format_type, pg_get_expr, pg_get_constraintdef, pg_get_indexdef, ...)
    # so the generated SQL matches what the server understands. Objects owned by
    # extensions are skipped because CREATE EXTENSION recreates them.
    class PostgresqlAdapter < BaseAdapter
      include Postgresql::Catalog
      include Postgresql::Deparse
      include Postgresql::Session
      include Postgresql::Dependencies
      include Postgresql::Extensions
      include Postgresql::Collations
      include Postgresql::Types
      include Postgresql::TextSearch
      include Postgresql::Functions
      include Postgresql::Sequences
      include Postgresql::Columns
      include Postgresql::Constraints
      include Postgresql::Tables
      include Postgresql::TableSettings
      include Postgresql::Indexes
      include Postgresql::Statistics
      include Postgresql::ForeignKeys
      include Postgresql::Views
      include Postgresql::Triggers
      include Postgresql::Rules
      include Postgresql::Policies
      include Postgresql::Comments
      include Postgresql::Coverage
      prepend Postgresql::LockRelease

      # @return [Symbol]
      def dialect = :postgresql

      # Session settings the dump needs while it loads
      #
      # @return [String] SQL statements
      def dump_header
        header = <<~SQL.strip
          SET client_encoding = 'UTF8';
          SET standard_conforming_strings = on;
          SET check_function_bodies = false;
        SQL
        # A single file creates the extensions of public before it sets the configured path
        extension_in_role_schema?(connection) ? "#{header}\nSET search_path TO public;" : header
      end

      # "$user" is the schema named like the role. When the dump creates it for an extension, it is
      # left out: every table would be created there instead of in public.
      #
      # @param search_path [String] Configured search path
      # @return [String] SQL statement
      def search_path_statement(search_path)
        entries = search_path.scan(/"(?:[^"]|"")*"|'(?:[^']|'')*'|[^\s,"']+/)
        search_path = entries.grep_v(/\A(["'])\$user\1\z/).join(', ').presence || Postgresql::DUMPED_SCHEMA if extension_in_role_schema?(connection)
        "SET search_path TO #{search_path};"
      end

      # @return [String] SQL statements written before the tables of a single-file dump
      def tables_preamble
        "SET default_tablespace = '';\n\nSET default_table_access_method = heap;"
      end

      # @return [Boolean]
      def supports_extensions? = true

      # @return [Boolean]
      def supports_materialized_views? = true

      # @return [Boolean]
      def supports_custom_types? = true

      # @return [Boolean]
      def supports_domains? = true

      # @return [Boolean]
      def supports_functions? = true

      # @return [Boolean]
      def supports_triggers? = true

      # @return [Boolean]
      def supports_sequences? = true

      # @return [Boolean]
      def supports_comments? = true

      # @return [Boolean]
      def supports_policies? = true

      # @return [Boolean]
      def supports_rules? = true

      # Get the current PostgreSQL database version
      #
      # @return [String] Normalized version string (e.g., "14.5")
      def database_version
        @database_version ||= parse_version(connection.select_value('SELECT version()'))
      end

      # Parse PostgreSQL version string into normalized format
      #
      # @param version_string [String] Raw version string from PostgreSQL
      #   (e.g., "PostgreSQL 14.5 (Ubuntu 14.5-1.pgdg20.04+1) on x86_64-pc-linux-gnu...")
      # @return [String] Normalized version (e.g., "14.5") or "unknown" if parsing fails
      def parse_version(version_string)
        version_string[/PostgreSQL (\d+\.\d+)/, 1] || 'unknown'
      end
    end
  end
end
