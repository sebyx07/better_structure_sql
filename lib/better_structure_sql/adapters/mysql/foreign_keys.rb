# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Foreign keys
      module ForeignKeys
        # Part of a key: the first characters of a column
        PREFIX = /`\(\d+\)/
        private_constant :PREFIX

        # Fetch all foreign keys from the current database
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of foreign key hashes with :table, :name, :columns, :foreign_schema (nil for
        #   the current database), :foreign_table, :foreign_columns, :on_update, :on_delete, :definition and
        #   :settings (session variables the statement needs)
        def fetch_foreign_keys(connection)
          tables = table_definitions(connection)
          unique_keys = unique_keys(connection, tables)

          tables.flat_map do |table|
            foreign_keys = table[:definition].foreign_keys.sort_by { |foreign_key| name_order(foreign_key[:name]) }
            foreign_keys.map do |foreign_key|
              foreign_key = with_default_actions(foreign_key)
              settings = { **key_settings(foreign_key, unique_keys), **table[:settings] }
              { table: table[:name], **foreign_key, definition: foreign_key_definition(foreign_key), settings: }
            end
          end
        end

        private

        # MySQL 8.4 refuses a foreign key to columns that are not all of a primary or unique key, unless told
        # otherwise. A database upgraded from an earlier version can have one.
        #
        # @param unique_keys [Hash] See #unique_keys
        # @return [Hash<Symbol, String>] Session variables for ALTER TABLE
        def key_settings(foreign_key, unique_keys)
          keys = unique_keys[foreign_key.values_at(:foreign_schema, :foreign_table)]
          keys.nil? || keys.include?(foreign_key[:foreign_columns]) ? {} : { restrict_fk_on_non_standard_key: 'OFF' }
        end

        # Primary and unique keys of every table, empty for a server that does not care
        #
        # @return [Hash<Array(String, String), Array<Array<String, nil>>>] [database (nil for the current one), table]
        #   => columns of each such key, nil for an expression or the first characters of a column
        def unique_keys(connection, tables)
          return {} if mariadb? || !version_at_least?(database_version, '8.4')

          tables.to_h do |table|
            definition = table[:definition]
            keys = definition.keys.select { |key| key[:kind] == 'UNIQUE' }.map { |key| key[:columns].zip(key[:parts]).map { |column, part| column unless part.match?(PREFIX) } }
            [[nil, table[:name]], [(definition.primary_key unless definition.primary_key_definition&.match?(PREFIX)), *keys].compact]
          end.merge(foreign_unique_keys(connection, tables))
        end

        # The same for the other databases that foreign keys refer to
        def foreign_unique_keys(connection, tables)
          databases = tables.flat_map { |table| table[:definition].foreign_keys.pluck(:foreign_schema) }.compact.uniq
          return {} if databases.empty?

          rows = connection.select_rows(<<~SQL.squish)
            SELECT TABLE_SCHEMA, TABLE_NAME, INDEX_NAME, NON_UNIQUE, CASE WHEN SUB_PART IS NULL THEN COLUMN_NAME END
            FROM information_schema.STATISTICS
            WHERE TABLE_SCHEMA IN (#{quoted_list(connection, databases)})
            ORDER BY TABLE_SCHEMA, TABLE_NAME, INDEX_NAME, SEQ_IN_INDEX
          SQL
          rows.group_by { |row| row.first(2) }.transform_values do |parts|
            parts.select { |part| part[3].zero? }.group_by(&:third).values.map { |key| key.map(&:last) }
          end
        end

        # The servers print every action but the one they assume, which is not the same on both
        def with_default_actions(foreign_key)
          default = mariadb? ? 'RESTRICT' : 'NO ACTION'
          foreign_key.merge(on_delete: foreign_key[:on_delete] || default, on_update: foreign_key[:on_update] || default)
        end

        # @return [String] FOREIGN KEY clause; NO ACTION is only written for MariaDB, which assumes RESTRICT
        def foreign_key_definition(foreign_key)
          foreign_table = foreign_key.values_at(:foreign_schema, :foreign_table).compact.map { |name| quote_identifier(name) }.join('.')
          actions = { 'ON DELETE' => foreign_key[:on_delete], 'ON UPDATE' => foreign_key[:on_update] }
          actions = actions.reject { |_event, action| action == 'NO ACTION' } unless mariadb?

          "FOREIGN KEY (#{quote_list(foreign_key[:columns])}) " \
            "REFERENCES #{foreign_table} (#{quote_list(foreign_key[:foreign_columns])})" \
            "#{actions.map { |event, action| " #{event} #{action}" }.join}"
        end

        def quote_list(names)
          names.map { |name| quote_identifier(name) }.join(', ')
        end
      end
    end
  end
end
