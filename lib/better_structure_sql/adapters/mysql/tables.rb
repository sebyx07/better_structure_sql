# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Tables, storage engine and primary keys
      module Tables
        # Fetch all tables from the current database
        #
        # Columns, primary keys and check constraints are fetched with one query each
        # for the whole schema, avoiding N+1 queries on large schemas.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of table hashes with :name, :schema, :engine, :collation,
        #   :columns, :primary_key, :constraints
        def fetch_tables(connection)
          table_rows = connection.select_rows(<<~SQL.squish)
            SELECT TABLE_NAME, TABLE_SCHEMA, ENGINE, TABLE_COLLATION
            FROM information_schema.TABLES
            WHERE TABLE_SCHEMA = DATABASE()
              AND TABLE_TYPE = 'BASE TABLE'
            ORDER BY TABLE_NAME
          SQL
          return [] if table_rows.empty?

          columns_by_table = fetch_all_columns(connection)
          primary_keys_by_table = fetch_all_primary_keys(connection)
          constraints_by_table = fetch_all_constraints(connection)

          table_rows.map do |name, schema, engine, collation|
            columns = with_generation_expressions(connection, name, columns_by_table[name])
            json_columns = mariadb_json_columns(constraints_by_table[name])

            {
              name:,
              schema:,
              engine:,
              collation:,
              columns: columns.map { |column| json_columns.include?(column[:name]) ? as_json_column(column) : column },
              primary_key: primary_keys_by_table[name],
              constraints: constraints_by_table[name].reject { |constraint| json_columns.include?(constraint[:name]) }
            }
          end
        end

        private

        # Batch fetch all primary keys of the current database
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Hash<String, Array<String>>] Hash of table_name => primary key column names in key order
        def fetch_all_primary_keys(connection)
          rows = connection.select_rows(<<~SQL.squish)
            SELECT TABLE_NAME, COLUMN_NAME
            FROM information_schema.KEY_COLUMN_USAGE
            WHERE TABLE_SCHEMA = DATABASE()
              AND CONSTRAINT_NAME = 'PRIMARY'
            ORDER BY TABLE_NAME, ORDINAL_POSITION
          SQL

          rows.each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |(table, column), result|
            result[table] << column
          end
        end
      end
    end
  end
end
