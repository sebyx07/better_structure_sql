# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Sqlite
      # Objects a dump leaves out, for {Doctor}
      module Coverage
        # First version that always has pragma_module_list
        MODULE_LIST_VERSION = '3.30.0'
        private_constant :MODULE_LIST_VERSION

        # Objects that exist and are not in the dump
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] See {BaseAdapter#fetch_undumped_objects}
        def fetch_undumped_objects(connection)
          attached_databases(connection) + unreadable_virtual_tables(connection)
        end

        private

        def attached_databases(connection)
          names = connection.select_values('SELECT name FROM pragma_database_list ORDER BY name') - %w[main temp]
          names.map { |name| { type: 'attached database', name:, reason: 'only the main database file is dumped' } }
        end

        # Virtual tables whose module this connection has not loaded: any query about them fails
        def unreadable_virtual_tables(connection)
          return [] unless version_at_least?(database_version, MODULE_LIST_VERSION)

          tables = connection.select_rows(<<~SQL)
            SELECT name, sql FROM sqlite_master WHERE type = 'table' AND rootpage = 0 ORDER BY name
          SQL
          modules = connection.select_values('SELECT lower(name) FROM pragma_module_list')

          tables.filter_map do |name, sql|
            module_name = virtual_table_module(sql)
            next if modules.include?(module_name.downcase)

            { type: 'virtual table', name:, reason: "its module #{module_name} is not loaded",
              error: 'The dump fails when it reads the table', fix: "Load the SQLite extension that has #{module_name} on every connection" }
          end
        end

        # @param sql [String] CREATE VIRTUAL TABLE statement
        # @return [String] Name after USING
        def virtual_table_module(sql)
          tokens = sql_tokens(sql)
          _, position = code_positions(tokens).each_cons(2).find { |keyword, _| tokens[keyword].casecmp?('USING') }
          identifier_name(tokens[position])
        end
      end
    end
  end
end
