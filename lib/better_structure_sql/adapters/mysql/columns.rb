# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Table columns: what SHOW CREATE TABLE leaves to the server or to the current database
      module Columns
        # A string, or the database MariaDB writes before a sequence
        SEQUENCE_DATABASE = /#{TableDefinition::STRING}|(?<call>\b(?:nextval|lastval|setval)\()(?<database>#{TableDefinition::IDENTIFIER})\./

        SPATIAL_TYPE = /\A(?:geometry|point|linestring|polygon|multi)/

        private

        # Complete a parsed column for the dump
        #
        # @param table [Hash] Its table, from #table_definitions
        # @param column [Hash] Column from {TableDefinition#columns}
        # @param spatial_reference [Integer, nil] See #fetch_spatial_references
        # @return [Hash] Column with its complete type, its collation and a portable default
        def dump_column(connection, table, column, spatial_reference)
          column = column.merge(
            type: spatial_reference ? "#{column[:type]} REF_SYSTEM_ID=#{spatial_reference}" : column[:type],
            collation: column[:collation] || default_collation(connection, column[:charset]),
            default: unqualify_sequences(column[:default], table[:schema]),
            attributes: attributes_with_null(column)
          )
          mariadb_json?(table, column) ? as_json_column(column) : column
        end

        # AUTO_INCREMENT makes a column NOT NULL, unless NULL follows it. The servers do not print that NULL.
        #
        # @return [String, nil]
        def attributes_with_null(column)
          return column[:attributes] unless column[:auto_increment] && column[:nullable]

          ['NULL', column[:attributes]].compact.join(' ')
        end

        # Spatial reference systems of MariaDB columns, which its SHOW CREATE TABLE leaves out
        #
        # @return [Hash<Array(String, String), Integer>] [table, column] => REF_SYSTEM_ID
        def fetch_spatial_references(connection, tables)
          return {} unless mariadb?
          return {} if tables.none? { |table| table[:definition].columns.any? { |column| SPATIAL_TYPE.match?(column[:type]) } }

          connection.select_rows(<<~SQL.squish).to_h { |table, column, id| [[table, column], id] }
            SELECT G_TABLE_NAME, G_GEOMETRY_COLUMN, SRID
            FROM information_schema.GEOMETRY_COLUMNS
            WHERE G_TABLE_SCHEMA = DATABASE()
              AND SRID <> 0
            ORDER BY G_TABLE_NAME, G_GEOMETRY_COLUMN
          SQL
        end

        # MySQL prints CHARACTER SET without COLLATE for the character set's default collation
        #
        # @return [String, nil] Collation or nil when the column prints neither, so has the table's
        def default_collation(connection, charset)
          return unless charset

          @default_collations ||= connection.select_rows(<<~SQL.squish).to_h
            SELECT CHARACTER_SET_NAME, DEFAULT_COLLATE_NAME
            FROM information_schema.CHARACTER_SETS
            ORDER BY CHARACTER_SET_NAME
          SQL
          @default_collations.fetch(charset)
        end

        # A default that names the dumped database would tie the dump to it
        #
        # @return [String, nil] SQL expression
        def unqualify_sequences(expression, schema)
          expression&.gsub(SEQUENCE_DATABASE) do |match|
            Regexp.last_match[:database] == quote_identifier(schema) ? Regexp.last_match[:call] : match
          end
        end

        # MariaDB implements JSON as LONGTEXT with a CHECK; such columns are dumped as JSON
        def mariadb_json?(table, column)
          mariadb? && column[:type] == 'longtext' && (column[:collation] || table[:collation]) == 'utf8mb4_bin' &&
            column[:attributes]&.end_with?(json_check(column))
        end

        # @return [Hash] Column hash declared as JSON (charset, collation and CHECK are implied)
        def as_json_column(column)
          column.merge(type: 'json', charset: nil, collation: nil,
                       attributes: column[:attributes].delete_suffix(json_check(column)).rstrip.presence)
        end

        def json_check(column)
          "CHECK (json_valid(#{quote_identifier(column[:name])}))"
        end
      end
    end
  end
end
