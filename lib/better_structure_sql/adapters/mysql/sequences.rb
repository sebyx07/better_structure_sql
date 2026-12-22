# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # MariaDB's sequences (MySQL has none)
      module Sequences
        # @return [Boolean]
        def supports_sequences? = mariadb?

        # Fetch all sequences from the current database
        #
        # SHOW CREATE SEQUENCE reports the start value, not the current one, and is the only
        # source of the cache size, comment and storage engine.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of sequence hashes with :schema, :name, :sql (statement without a trailing ";")
        def fetch_sequences(connection)
          return [] unless supports_sequences?

          names = connection.select_values(<<~SQL.squish)
            SELECT TABLE_NAME
            FROM information_schema.TABLES
            WHERE TABLE_SCHEMA = DATABASE()
              AND TABLE_TYPE = 'SEQUENCE'
            ORDER BY TABLE_NAME, CAST(TABLE_NAME AS BINARY)
          SQL

          names.map { |name| { schema: 'public', name:, sql: show_create(connection, "SHOW CREATE SEQUENCE #{quote_identifier(name)}", 1) } }
        end
      end
    end
  end
end
