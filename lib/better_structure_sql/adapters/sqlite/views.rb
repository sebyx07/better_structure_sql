# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Sqlite
      # Views
      module Views
        # Fetch all views from the database
        #
        # SQLite resolves the relations of a view when it is read, not when it is
        # created, so name order loads even when a view reads a later one.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of view hashes with :schema, :name, :definition, :sql, :updatable
        #   (:definition is the SELECT statement; :sql the original CREATE VIEW statement)
        def fetch_views(connection)
          connection.select_rows("SELECT name, sql FROM sqlite_master WHERE type = 'view' ORDER BY name").map do |name, stored|
            # SQLite stores a view without the whitespace at its end, unless a tag follows
            sql = QueryLogTags.strip(stored, dialect: :sqlite).rstrip
            {
              schema: 'main',
              name:,
              definition: view_select(sql),
              sql: terminable(sql),
              updatable: false # SQLite views are read-only unless INSTEAD OF triggers exist
            }
          end
        end

        private

        # Extract the SELECT statement from a CREATE VIEW statement
        #
        # @param sql [String] CREATE VIEW statement from sqlite_master
        # @return [String] View query: everything after the first AS, which the view name
        #   and column list cannot contain unquoted
        # @raise [IntrospectionError] If the statement cannot be parsed
        def view_select(sql)
          tokens = sql_tokens(sql)
          keyword = tokens.index { |token| token.casecmp?('AS') }
          raise IntrospectionError, "Unable to parse view definition: #{sql}" unless keyword

          tokens.drop(keyword + 1).join.lstrip
        end
      end
    end
  end
end
