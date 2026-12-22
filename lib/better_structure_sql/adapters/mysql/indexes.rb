# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Secondary indexes
      module Indexes
        # Fetch all secondary indexes from the current database, except those CREATE TABLE holds
        #
        # Each index carries a complete CREATE INDEX :definition covering prefix lengths,
        # descending and functional key parts, FULLTEXT, SPATIAL and VECTOR indexes, and every
        # option the server prints (algorithm, parser, visibility, comment, ...).
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of index hashes with :table, :name, :columns, :unique, :definition
        def fetch_indexes(connection)
          table_definitions(connection).flat_map do |table|
            (sorted_keys(table) - inline_keys(table)).map do |key|
              {
                table: table[:name],
                name: key[:name],
                columns: key[:columns].compact,
                unique: key[:kind] == 'UNIQUE',
                definition: "CREATE #{"#{key[:kind]} " if key[:kind]}INDEX #{quote_identifier(key[:name])} " \
                            "ON #{quote_identifier(table[:name])} (#{key[:parts].join(', ')})#{key[:options]}"
              }
            end
          end
        end

        private

        # Keys that cannot be added once the table exists
        #
        # The server rejects a table whose AUTO_INCREMENT column has no key, and refuses to alter
        # one with a zero date default. MariaDB adds no unique index to a system-versioned table.
        #
        # @param table [Hash] Table from #table_definitions
        # @return [Array<Hash>] Keys from {TableDefinition#keys}
        def inline_keys(table)
          return sorted_keys(table) if table[:versioned] || table[:settings].any?

          definition = table[:definition]
          counter = definition.columns.find { |column| column[:auto_increment] }&.fetch(:name)
          return [] if counter.nil? || definition.primary_key.first == counter

          sorted_keys(table).select { |key| key[:columns].include?(counter) }.min_by(1) { |key| key[:columns].index(counter) }
        end

        # @return [String] Key as an entry of the CREATE TABLE list
        def key_item(key)
          "#{"#{key[:kind]} " if key[:kind]}KEY #{quote_identifier(key[:name])} (#{key[:parts].join(', ')})#{key[:options]}"
        end

        def sorted_keys(table)
          table[:definition].keys.sort_by { |key| name_order(key[:name]) }
        end
      end
    end
  end
end
