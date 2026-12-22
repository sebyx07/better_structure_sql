# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Sqlite
      # PRAGMA settings stored in the database file (dumped as the extensions section)
      module Pragmas
        # Persistent PRAGMAs that describe the database file (all default to 0)
        PERSISTENT_PRAGMAS = %w[application_id auto_vacuum user_version].freeze

        # Fetch PRAGMA settings stored in the database file, in the format of the extensions section
        #
        # Only persistent, schema-level PRAGMAs with non-default values are returned.
        # Connection-scoped settings (journal_mode, synchronous, cache_size,
        # foreign_keys, ...) are configured by Rails per connection, are not part
        # of the schema, and would make the dump differ between environments.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of PRAGMA hashes with :name, :value, :sql
        def fetch_extensions(connection)
          PERSISTENT_PRAGMAS.filter_map do |name|
            value = connection.select_value("PRAGMA #{name}")
            { name:, value:, sql: pragma_statement(name, value) } unless value.zero?
          end
        end

        private

        # auto_vacuum is fixed once the file has its first page, and Rails writes that page by
        # switching to WAL as soon as it connects: only a VACUUM applies the setting then
        def pragma_statement(name, value)
          statement = "PRAGMA #{name} = #{value};"
          name == 'auto_vacuum' ? "#{statement}\nVACUUM;" : statement
        end
      end
    end
  end
end
