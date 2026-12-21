# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Table and column comments
      module Comments
        # Fetch comments on database objects
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Hash] Hash with object types as keys (:tables, :columns)
        def fetch_comments(connection)
          {
            tables: fetch_table_comments(connection),
            columns: fetch_column_comments(connection),
            indexes: {},  # MySQL doesn't support index comments via information_schema
            views: {},    # MySQL doesn't expose view comments via information_schema
            functions: {}, # MySQL doesn't expose function comments via information_schema
            procedures: {}
          }
        end

        private

        # Fetch comments on tables
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Hash<String, String>] Hash of table_name => comment
        def fetch_table_comments(connection)
          connection.select_rows(<<~SQL.squish).to_h
            SELECT TABLE_NAME, TABLE_COMMENT
            FROM information_schema.TABLES
            WHERE TABLE_SCHEMA = DATABASE()
              AND TABLE_TYPE = 'BASE TABLE'
              AND TABLE_COMMENT != ''
            ORDER BY TABLE_NAME
          SQL
        end

        # Fetch comments on columns
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Hash<Array(String, String), String>] Hash of [table_name, column_name] => comment
        def fetch_column_comments(connection)
          rows = connection.select_rows(<<~SQL.squish)
            SELECT TABLE_NAME, COLUMN_NAME, COLUMN_COMMENT
            FROM information_schema.COLUMNS
            WHERE TABLE_SCHEMA = DATABASE()
              AND COLUMN_COMMENT != ''
            ORDER BY TABLE_NAME, ORDINAL_POSITION
          SQL

          rows.to_h { |table, column, comment| [[table, column], comment] }
        end
      end
    end
  end
end
