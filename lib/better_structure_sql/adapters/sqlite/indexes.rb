# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Sqlite
      # Explicitly created indexes
      module Indexes
        # One row per key part, whose name is NULL when it is an expression. Indexes SQLite
        # creates implicitly for PRIMARY KEY/UNIQUE constraints have no SQL and are
        # recreated by their CREATE TABLE.
        INDEXES_SQL = <<~SQL
          SELECT m.tbl_name, m.name, m.sql, i.name AS column_name
          FROM sqlite_master m, pragma_index_info(m.name, 'main') i
          WHERE m.type = 'index' AND m.sql IS NOT NULL
          ORDER BY m.tbl_name, m.name, i.seqno
        SQL
        private_constant :INDEXES_SQL

        # Fetch all explicitly created indexes from the database
        #
        # The definition is the original CREATE INDEX statement, so partial
        # (WHERE) and expression indexes are preserved. :columns omits expressions.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of index hashes with :table, :name, :columns, :unique, :type, :definition
        def fetch_indexes(connection)
          shadow_tables = shadow_table_names(connection)

          connection.select_rows(INDEXES_SQL).group_by { |row| row.first(3) }.filter_map do |(table, name, sql), rows|
            next if shadow_tables.include?(table)

            {
              table:,
              name:,
              columns: rows.filter_map(&:last),
              unique: sql.match?(/\ACREATE\s+UNIQUE\b/i),
              type: 'BTREE',
              definition: terminable(QueryLogTags.strip(sql, dialect: :sqlite))
            }
          end
        end
      end
    end
  end
end
