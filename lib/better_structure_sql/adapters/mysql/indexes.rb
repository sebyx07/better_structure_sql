# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Secondary indexes
      module Indexes
        # Fetch all secondary indexes from the current database
        #
        # A dump has them in CREATE TABLE, see {Tables#fetch_tables}: the server fills a table with its keys in one
        # step, and creates it again for each one that comes later.
        #
        # Each index carries a complete CREATE INDEX :definition covering prefix lengths,
        # descending and functional key parts, FULLTEXT, SPATIAL and VECTOR indexes, and every
        # option the server prints (algorithm, parser, visibility, comment, ...).
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of index hashes with :table, :name, :columns, :unique, :definition
        def fetch_indexes(connection)
          table_definitions(connection).flat_map do |table|
            sorted_keys(table[:definition]).map do |key|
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

        # @return [String] Key as an entry of the CREATE TABLE list
        def key_item(key)
          "#{"#{key[:kind]} " if key[:kind]}KEY #{quote_identifier(key[:name])} (#{key[:parts].join(', ')})#{key[:options]}"
        end

        # @param definition [TableDefinition]
        # @return [Array<Hash>] Its keys by name, after the one that replaces a missing primary key
        def sorted_keys(definition)
          clustered = definition.keys.first(1).select { |key| clustered?(definition, key) }
          clustered + (definition.keys - clustered).sort_by { |key| key[:name] }
        end

        # Without a primary key, the server orders the rows by the first unique key of stored columns that allow no NULL.
        # Such a key comes first in what it prints. The name of a period, which is no column, stands for two of them.
        def clustered?(definition, key)
          return false if definition.primary_key.any? || key[:kind] != 'UNIQUE' || key[:parts].any?(TableDefinition::PREFIX)

          unsuitable = definition.columns.select { |column| column[:nullable] || column.dig(:generated, :kind) == 'VIRTUAL' }
          !key[:columns].intersect?([nil, *unsuitable.pluck(:name)])
        end
      end
    end
  end
end
