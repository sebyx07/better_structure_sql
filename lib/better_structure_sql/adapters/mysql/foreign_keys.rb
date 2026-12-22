# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Foreign keys
      module ForeignKeys
        # Fetch all foreign keys from the current database
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of foreign key hashes with :table, :name, :columns, :foreign_schema (nil for
        #   the current database), :foreign_table, :foreign_columns, :on_update, :on_delete, :definition and
        #   :settings (session variables the statement needs)
        def fetch_foreign_keys(connection)
          tables = table_definitions(connection)
          unique_columns = tables.to_h { |table| [table[:name], unique_columns(table[:definition])] }

          tables.flat_map do |table|
            foreign_keys = table[:definition].foreign_keys.sort_by { |foreign_key| name_order(foreign_key[:name]) }
            foreign_keys.map do |foreign_key|
              foreign_key = with_default_actions(foreign_key)
              settings = { **key_settings(foreign_key, unique_columns), **table[:settings] }
              { table: table[:name], **foreign_key, definition: foreign_key_definition(foreign_key), settings: }
            end
          end
        end

        private

        # MySQL 8.4 refuses a foreign key to columns that are not all of a primary or unique key, unless told
        # otherwise. A database upgraded from an earlier version can have one.
        #
        # @param unique_columns [Hash<String, Array<Array<String>>>] Table => columns of each such key
        # @return [Hash<Symbol, String>] Session variables for ALTER TABLE
        def key_settings(foreign_key, unique_columns)
          return {} if mariadb? || foreign_key[:foreign_schema] || !version_at_least?(database_version, '8.4')

          keys = unique_columns[foreign_key[:foreign_table]]
          keys.nil? || keys.include?(foreign_key[:foreign_columns]) ? {} : { restrict_fk_on_non_standard_key: 'OFF' }
        end

        def unique_columns(definition)
          [definition.primary_key, *definition.keys.select { |key| key[:kind] == 'UNIQUE' }.pluck(:columns)]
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
