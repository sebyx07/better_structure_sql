# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Table columns: types, defaults, generation expressions, MariaDB JSON
      module Columns
        # Numeric data types whose literal defaults are emitted unquoted
        NUMERIC_TYPES = %w[tinyint smallint mediumint int integer bigint decimal numeric float double real year].freeze

        # Generation expression of a column line in SHOW CREATE TABLE output
        GENERATED_EXPRESSION = /GENERATED ALWAYS AS \((.*)\) (?:VIRTUAL|STORED|PERSISTENT)\b/

        # Defaults that MySQL accepts without the parentheses required around other expressions
        TEMPORAL_DEFAULT = /\A(?:CURRENT_TIMESTAMP|NOW|LOCALTIME|LOCALTIMESTAMP)(?:\(\d*\))?\z/i

        private

        # Batch fetch all columns of the current database
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Hash<String, Array<Hash>>] Hash of table_name => array of column hashes
        def fetch_all_columns(connection)
          rows = connection.select_all(<<~SQL.squish)
            SELECT
              TABLE_NAME, COLUMN_NAME, DATA_TYPE, COLUMN_TYPE, IS_NULLABLE, COLUMN_DEFAULT, EXTRA,
              CHARACTER_SET_NAME, COLLATION_NAME,
              CHARACTER_MAXIMUM_LENGTH, NUMERIC_PRECISION, NUMERIC_SCALE
            FROM information_schema.COLUMNS
            WHERE TABLE_SCHEMA = DATABASE()
            ORDER BY TABLE_NAME, ORDINAL_POSITION
          SQL

          rows.each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |row, result|
            result[row['TABLE_NAME']] << build_column(row)
          end
        end

        # Build a column hash from an information_schema.COLUMNS row
        #
        # @param row [Hash] information_schema.COLUMNS row keyed by column name
        # @return [Hash] Column hash; :type is the full COLUMN_TYPE (e.g. "int unsigned",
        #   "datetime(6)", "enum('a','b')") and :default is a SQL fragment
        def build_column(row)
          extra = row['EXTRA']
          {
            name: row['COLUMN_NAME'],
            type: row['COLUMN_TYPE'],
            data_type: row['DATA_TYPE'],
            nullable: row['IS_NULLABLE'] == 'YES',
            default: column_default_sql(row['DATA_TYPE'], row['COLUMN_DEFAULT'], extra),
            length: row['CHARACTER_MAXIMUM_LENGTH'],
            precision: row['NUMERIC_PRECISION'],
            scale: row['NUMERIC_SCALE'],
            column_type: row['COLUMN_TYPE'],
            extra:,
            auto_increment: extra.include?('auto_increment'),
            on_update: extra[/on update (.+)\z/i, 1],
            generated: generated_column(extra),
            charset: row['CHARACTER_SET_NAME'],
            collation: row['COLLATION_NAME']
          }
        end

        # Convert COLUMN_DEFAULT into the SQL that recreates it
        #
        # MySQL stores literal defaults unquoted and flags expression defaults
        # with DEFAULT_GENERATED; MariaDB already stores SQL (quoted literals,
        # bare expressions, and the string 'NULL' for no default).
        #
        # @return [String, nil] SQL default fragment or nil when the column has no default
        def column_default_sql(data_type, default, extra)
          return mariadb_default(default) if mariadb?
          return nil if default.nil?
          return expression_default(unescape_expression(default)) if extra.include?('DEFAULT_GENERATED')
          return default if data_type == 'bit' || NUMERIC_TYPES.include?(data_type)

          quote_string(default)
        end

        # @return [String, nil] MariaDB default (already SQL) or nil for NULL
        def mariadb_default(default)
          default unless default.nil? || default == 'NULL'
        end

        # Wrap expression defaults in parentheses, as MySQL 8.0.13+ requires
        #
        # @return [String] SQL default fragment
        def expression_default(expression)
          TEMPORAL_DEFAULT.match?(expression) ? expression : "(#{expression})"
        end

        # @return [Hash, nil] { kind: } for generated columns, kind being "STORED" or
        #   "VIRTUAL" (MariaDB's PERSISTENT is its alias for STORED); the expression
        #   is added by #with_generation_expressions
        def generated_column(extra)
          storage = extra[/\b(VIRTUAL|STORED|PERSISTENT) GENERATED\b/i, 1]
          return nil unless storage

          { kind: storage.casecmp?('VIRTUAL') ? 'VIRTUAL' : 'STORED' }
        end

        # Add generation expressions to a table's generated columns
        #
        # information_schema.COLUMNS.GENERATION_EXPRESSION keeps the expression as
        # the creating session printed it (its charset introducers, no implicit
        # CONVERT), which MySQL canonicalizes differently once the dump is loaded.
        # SHOW CREATE TABLE prints the canonical form, keeping dump/load/dump stable.
        #
        # @return [Array<Hash>] The columns, generated ones carrying :expression
        def with_generation_expressions(connection, table, columns)
          return columns if columns.none? { |column| column[:generated] }

          create_table = show_create(connection, "SHOW CREATE TABLE #{quote_identifier(table)}", 1)
          columns.each do |column|
            next unless column[:generated]

            line = create_table.lines.find { |text| text.start_with?("  #{quote_identifier(column[:name])} ") }
            column[:generated][:expression] = line&.[](GENERATED_EXPRESSION, 1)
            raise Error, "Unable to find expression of generated column #{table}.#{column[:name]}" unless column[:generated][:expression]
          end
        end

        # MariaDB implements JSON as LONGTEXT plus a column-level CHECK
        # (json_valid(`col`)) named after the column; such columns are dumped as
        # JSON so loading recreates exactly that, not a table-level constraint.
        #
        # @param constraints [Array<Hash>] A table's CHECK constraints
        # @return [Array<String>] Names of the table's JSON columns
        def mariadb_json_columns(constraints)
          return [] unless mariadb?

          constraints.select { |constraint| constraint[:definition] == "CHECK (json_valid(`#{constraint[:name]}`))" }
                     .pluck(:name)
        end

        # @return [Hash] Column hash declared as JSON (charset and collation are implied)
        def as_json_column(column)
          column.merge(type: 'json', charset: nil, collation: nil)
        end
      end
    end
  end
end
