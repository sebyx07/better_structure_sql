# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Foreign keys
      module ForeignKeys
        # Fetch all foreign keys from the current database
        #
        # A dump has them in CREATE TABLE, see {Tables#fetch_tables}.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of foreign key hashes with :table, :name, :columns, :foreign_schema (nil for
        #   the current database), :foreign_table, :foreign_columns, :on_update, :on_delete and :definition
        def fetch_foreign_keys(connection)
          foreign_keys_of(table_definitions(connection))
        end

        private

        # A table can refer to one that comes later in the dump, to itself, or to one that was dropped with the checks off
        #
        # @return [Array<String>] SQL statements in front of the tables
        def foreign_key_settings(connection)
          tables = table_definitions(connection)
          settings = ['SET foreign_key_checks = 0;']
          settings << 'SET restrict_fk_on_non_standard_key = OFF;' if non_standard_keys?(foreign_keys_of(tables), unique_keys(connection, tables))
          settings
        end

        # @param tables [Array<Hash>] Tables from #table_definitions
        # @return [Array<Hash>] See #fetch_foreign_keys
        def foreign_keys_of(tables)
          columns = tables.to_h { |table| [table[:name].downcase, table[:definition].columns.pluck(:name)] }
          tables.flat_map do |table|
            table[:definition].foreign_keys.sort_by { |foreign_key| foreign_key[:name] }.map do |foreign_key|
              foreign_key = with_default_actions(with_existing_columns(foreign_key, columns))
              { table: table[:name], **foreign_key, definition: foreign_key_definition(foreign_key) }
            end
          end
        end

        # A foreign key created before the table it refers to keeps the names as they were typed. The server compares
        # them without case, and prints those of the table once the key is created again.
        #
        # @param columns [Hash<String, Array<String>>] Table name in lower case => its columns
        def with_existing_columns(foreign_key, columns)
          return foreign_key if foreign_key[:foreign_schema]

          existing = columns.fetch(foreign_key[:foreign_table].downcase, [])
          foreign_key.merge(foreign_columns: foreign_key[:foreign_columns].map { |name| existing.find { |column| column.casecmp?(name) } || name })
        end

        # MySQL 8.4 refuses a foreign key to columns that are not all of a primary or unique key, and one of columns that
        # refer to themselves, unless told otherwise. A database upgraded from an earlier version can have one.
        #
        # @param unique_keys [Hash] See #unique_keys
        # @return [Boolean] Whether any of the foreign keys is of that kind
        def non_standard_keys?(foreign_keys, unique_keys)
          foreign_keys.any? do |foreign_key|
            keys = unique_keys[foreign_key.values_at(:foreign_schema, :foreign_table)]
            keys && (keys.exclude?(foreign_key[:foreign_columns]) || refers_to_itself?(foreign_key))
          end
        end

        def refers_to_itself?(foreign_key)
          foreign_key.values_at(:foreign_schema, :foreign_table, :foreign_columns) == [nil, *foreign_key.values_at(:table, :columns)]
        end

        # Primary and unique keys of every table, empty for a server that does not care
        #
        # @return [Hash<Array(String, String), Array<Array<String, nil>>>] [database (nil for the current one), table]
        #   => columns of each such key, nil for an expression or the first characters of a column
        def unique_keys(connection, tables)
          return {} if mariadb? || !version_at_least?(database_version, '8.4')

          tables.to_h do |table|
            definition = table[:definition]
            keys = definition.keys.select { |key| key[:kind] == 'UNIQUE' }.map { |key| key[:columns].zip(key[:parts]).map { |column, part| column unless part.match?(TableDefinition::PREFIX) } }
            [[nil, table[:name]], [(definition.primary_key unless definition.primary_key_definition&.match?(TableDefinition::PREFIX)), *keys].compact]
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

        # @return [String] Foreign key as an entry of the CREATE TABLE list
        def foreign_key_item(foreign_key)
          "CONSTRAINT #{quote_identifier(foreign_key[:name])} #{foreign_key[:definition]}"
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
