# frozen_string_literal: true

module BetterStructureSql
  # Introspection facade for database metadata extraction
  #
  # One method per object type, for all supported databases: `Introspection.fetch_tables(connection)`
  # returns what {Adapters::BaseAdapter#fetch_tables} describes. Introspection errors
  # propagate: a dump silently missing objects is worse than a failed dump.
  module Introspection
    # Object types, in the order a dump creates them
    OBJECT_TYPES = %i[
      extensions collations custom_types text_search_objects functions sequences tables indexes statistics table_settings
      foreign_keys views materialized_views triggers rules comments policies events
    ].freeze

    class << self
      OBJECT_TYPES.each do |type|
        define_method(:"fetch_#{type}") do |connection|
          Adapters::Registry.adapter_for(connection, adapter_override: BetterStructureSql.configuration.adapter)
                            .public_send(:"fetch_#{type}", connection)
        end
      end

      # Fetches enum types only
      #
      # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
      # @return [Array<Hash>] Array of enum type metadata hashes
      def fetch_enums(connection)
        fetch_custom_types(connection).select { |type| type[:type] == 'enum' }
      end
    end
  end
end
