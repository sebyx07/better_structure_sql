# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Sqlite
      # PRAGMA settings stored in the database file (dumped as the extensions section)
      module Pragmas
        # Persistent PRAGMAs that describe the database file (all default to 0)
        PERSISTENT_PRAGMAS = %w[application_id auto_vacuum user_version].freeze

        # Fetch extensions (PRAGMA settings for SQLite)
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of PRAGMA setting hashes with :name, :value, :sql
        # @note SQLite doesn't support extensions like PostgreSQL, but returns important PRAGMA settings
        def fetch_extensions(connection)
          # SQLite doesn't support extensions like PostgreSQL, but we can fetch PRAGMA settings
          # Return them in a format compatible with the extensions section
          fetch_pragma_settings(connection)
        end

        # Fetch PRAGMA settings stored in the database file
        #
        # Only persistent, schema-level PRAGMAs with non-default values are returned.
        # Connection-scoped settings (journal_mode, synchronous, cache_size,
        # foreign_keys, ...) are configured by Rails per connection, are not part
        # of the schema, and would make the dump differ between environments.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of PRAGMA hashes with :name, :value, :sql
        def fetch_pragma_settings(connection)
          PERSISTENT_PRAGMAS.filter_map do |pragma_name|
            value = connection.select_value("PRAGMA #{pragma_name}")
            next if value.to_i.zero?

            { name: pragma_name, value:, sql: "PRAGMA #{pragma_name} = #{value};" }
          end
        end
      end
    end
  end
end
