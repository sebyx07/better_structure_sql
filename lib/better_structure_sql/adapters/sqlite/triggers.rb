# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Sqlite
      # Triggers
      module Triggers
        # Fetch all triggers from the database
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of trigger hashes with :schema, :name, :table_name, :timing, :event, :definition
        def fetch_triggers(connection)
          query = triggers_query
          connection.execute(query).map { |row| build_trigger_hash(row) }
        end

        private

        # SQL query for fetching triggers
        #
        # @return [String] SQL query string
        def triggers_query
          <<~SQL.squish
            SELECT name, tbl_name, sql
            FROM sqlite_master
            WHERE type = 'trigger'
            ORDER BY tbl_name, name
          SQL
        end

        # Build trigger hash from query row
        #
        # @param row [Hash] Row from triggers query
        # @return [Hash] Trigger hash with parsed timing and event
        def build_trigger_hash(row)
          sql = row['sql'] || row[2] || ''

          {
            schema: 'main',
            name: row['name'] || row[0],
            table_name: row['tbl_name'] || row[1],
            timing: parse_trigger_timing(sql),
            event: parse_trigger_event(sql),
            definition: sql
          }
        end

        # Parse trigger timing from SQL
        #
        # @param sql [String] Trigger SQL definition
        # @return [String] Timing ('BEFORE', 'AFTER', or 'INSTEAD OF')
        def parse_trigger_timing(sql)
          timing_match = sql.match(/\b(BEFORE|AFTER|INSTEAD OF)\b/i)
          timing_match ? timing_match.captures.first.upcase : 'AFTER'
        end

        # Parse trigger event from SQL
        #
        # @param sql [String] Trigger SQL definition
        # @return [String] Event ('INSERT', 'UPDATE', or 'DELETE')
        def parse_trigger_event(sql)
          event_match = sql.match(/\b(INSERT|UPDATE|DELETE)\b/i)
          event_match ? event_match.captures.first.upcase : 'INSERT'
        end
      end
    end
  end
end
