# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Secondary indexes
      module Indexes
        # Fetch all secondary indexes from the current database
        #
        # Each index carries a complete CREATE INDEX :definition covering prefix
        # lengths, descending key parts, functional key parts (MySQL 8.0.13+),
        # FULLTEXT/SPATIAL indexes and invisible indexes.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of index hashes with :table, :name, :columns, :unique, :type, :definition
        def fetch_indexes(connection)
          rows = connection.select_rows(<<~SQL.squish)
            SELECT TABLE_NAME, INDEX_NAME, COLUMN_NAME, NON_UNIQUE, INDEX_TYPE, SUB_PART, COLLATION,
                   #{index_expression_columns}
            FROM information_schema.STATISTICS
            WHERE TABLE_SCHEMA = DATABASE()
              AND INDEX_NAME != 'PRIMARY'
            ORDER BY TABLE_NAME, INDEX_NAME, SEQ_IN_INDEX
          SQL

          rows.group_by { |row| row[0..1] }.map { |(table, name), parts| build_index(table, name, parts) }
        end

        private

        # STATISTICS.EXPRESSION and IS_VISIBLE exist only on MySQL 8.0.13+
        #
        # @return [String] SELECT list fragment yielding expression and visibility
        def index_expression_columns
          if !mariadb? && version_at_least?(database_version, '8.0.13')
            'EXPRESSION, IS_VISIBLE'
          else
            "NULL AS EXPRESSION, 'YES' AS IS_VISIBLE"
          end
        end

        # Build an index hash from its STATISTICS rows (one per key part)
        #
        # @return [Hash] Index hash with complete :definition
        def build_index(table, name, parts)
          _table, _name, _column, non_unique, index_type, = parts.first
          unique = non_unique.to_i.zero?
          key_parts = parts.map { |part| index_key_part(*part.values_at(2, 5, 6, 7)) }
          visibility = parts.first[8] == 'NO' ? ' INVISIBLE' : ''

          {
            table:,
            name:,
            columns: parts.filter_map { |part| part[2] },
            unique:,
            type: index_type,
            definition: "CREATE #{index_kind(index_type, unique)}INDEX #{quote_identifier(name)} " \
                        "ON #{quote_identifier(table)} (#{key_parts.join(', ')})#{visibility}"
          }
        end

        # @return [String] One key part: `col`, `col`(10), (expression), optionally DESC
        def index_key_part(column, sub_part, collation, expression)
          part = expression ? "(#{unescape_expression(expression)})" : quote_identifier(column)
          part += "(#{sub_part})" if sub_part
          part += ' DESC' if collation == 'D'
          part
        end

        # @return [String] Index modifier keyword ("UNIQUE ", "FULLTEXT ", "SPATIAL " or "")
        def index_kind(index_type, unique)
          return "#{index_type} " if %w[FULLTEXT SPATIAL].include?(index_type)

          unique ? 'UNIQUE ' : ''
        end
      end
    end
  end
end
