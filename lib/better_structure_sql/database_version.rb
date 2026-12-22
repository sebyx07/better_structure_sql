# frozen_string_literal: true

module BetterStructureSql
  # Version of the database server behind a connection
  module DatabaseVersion
    # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
    # @return [String] Normalized version (e.g., "16.4"), "unknown" when the server reports none
    def self.detect(connection = BetterStructureSql.connection)
      Adapters::Registry.adapter_for(connection, adapter_override: BetterStructureSql.configuration.adapter).database_version
    end
  end

  # What {DatabaseVersion} was called when the gem read PostgreSQL only
  PgVersion = DatabaseVersion
end
