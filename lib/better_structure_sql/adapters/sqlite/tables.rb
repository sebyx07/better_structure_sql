# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Sqlite
      # Tables, replayed verbatim from sqlite_master
      module Tables
        # PRAGMA table_xinfo "hidden" values marking generated columns
        GENERATED_COLUMN_KINDS = { 2 => 'VIRTUAL', 3 => 'STORED' }.freeze

        # Fetch all tables from the database
        #
        # :sql holds the original CREATE TABLE statement from sqlite_master, the
        # only lossless source for AUTOINCREMENT, WITHOUT ROWID, STRICT, generated
        # column expressions, collations and constraint names.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of table hashes with :name, :schema, :sql, :columns, :primary_key, :constraints
        def fetch_tables(connection)
          connection.execute(tables_query).map do |row|
            table_info = connection.execute("PRAGMA table_xinfo(#{quote_identifier(row['name'])})").to_a

            {
              name: row['name'],
              schema: 'main',
              sql: row['sql'],
              columns: extract_columns_from_table_info(table_info, row['sql']),
              primary_key: extract_primary_key_from_table_info(table_info),
              constraints: extract_check_constraints(row['sql'])
            }
          end
        end

        private

        # Query for tables, excluding SQLite's own (sqlite_%)
        #
        # schema_migrations and ar_internal_metadata are dumped like on the other
        # adapters: a loaded dump needs schema_migrations for its INSERT, or every
        # migration is pending.
        #
        # @return [String] SQL query returning name and sql
        def tables_query
          <<~SQL.squish
            SELECT name, sql
            FROM sqlite_master
            WHERE type = 'table'
              AND name NOT LIKE 'sqlite_%'
            ORDER BY name
          SQL
        end

        # Fetch table names from the database
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<String>] Array of table names
        def fetch_table_names(connection)
          connection.execute(tables_query).pluck('name')
        end

        # Extract columns from PRAGMA table_xinfo rows
        #
        # table_xinfo (unlike table_info) includes generated columns, flagged by
        # hidden = 2 (VIRTUAL) or 3 (STORED). The declared type is kept verbatim
        # (e.g. "varchar(255)") because Rails derives column limits from it.
        #
        # @param table_info [Array<Hash>] Rows from PRAGMA table_xinfo
        # @param sql [String] CREATE TABLE statement (source of generation expressions)
        # @return [Array<Hash>] Array of column hashes
        def extract_columns_from_table_info(table_info, sql)
          table_info.reject { |row| row['hidden'] == 1 }.map do |row|
            {
              name: row['name'],
              type: row['type'],
              nullable: row['notnull'].to_i.zero?,
              default: row['dflt_value'],
              primary_key: row['pk'].to_i.positive?,
              generated: generated_column(sql, row['name'], GENERATED_COLUMN_KINDS[row['hidden']])
            }
          end
        end

        # Generation expression of a generated column, parsed from CREATE TABLE
        #
        # @param sql [String] CREATE TABLE statement
        # @param name [String] Column name
        # @param kind [String, nil] "VIRTUAL", "STORED" or nil for ordinary columns
        # @return [Hash, nil] { expression:, kind: } for generated columns
        def generated_column(sql, name, kind)
          return nil unless kind

          definition = table_elements(sql).find { |element| element_name(element).casecmp?(name) }
          open_index = definition.index(/\bAS\s*\(/i)
          raise Error, "Unable to find expression of generated column #{name} in: #{sql}" unless open_index

          expression = balanced_parenthesized(definition, definition.index('(', open_index))
          { expression: expression[1...-1].strip, kind: }
        end

        # Extract primary key columns from PRAGMA table_xinfo rows
        #
        # @param table_info [Array<Hash>] Rows from PRAGMA table_xinfo
        # @return [Array<String>] Primary key column names in key order (pk is the 1-based position)
        def extract_primary_key_from_table_info(table_info)
          table_info
            .select { |row| row['pk'].to_i.positive? }
            .sort_by { |row| row['pk'] }
            .pluck('name')
        end

        # Extract named CHECK constraints from a CREATE TABLE statement
        #
        # @param sql [String, nil] CREATE TABLE statement
        # @return [Array<Hash>] Constraint hashes whose :definition is "CHECK (...)"
        def extract_check_constraints(sql)
          return [] unless sql

          constraints = []
          sql.scan(/CONSTRAINT\s+("(?:[^"]|"")+"|`[^`]+`|\[[^\]]+\]|\w+)\s+CHECK\s*\(/i) do |(name)|
            expression = balanced_parenthesized(sql, Regexp.last_match.end(0) - 1)
            constraints << { name:, definition: "CHECK #{expression}", type: :check }
          end
          constraints
        end
      end
    end
  end
end
