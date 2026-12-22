# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Triggers in firing order
      module Triggers
        # Fetch all triggers from the current database
        #
        # Triggers sharing a table, timing and event are returned in firing order
        # (ACTION_ORDER) so that re-creating them in dump order keeps that order.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of trigger hashes with :table, :name, :event, :timing, :definition
        def fetch_triggers(connection)
          rows = connection.select_rows(<<~SQL.squish)
            SELECT TRIGGER_NAME, EVENT_MANIPULATION, EVENT_OBJECT_TABLE, ACTION_TIMING
            FROM information_schema.TRIGGERS
            WHERE TRIGGER_SCHEMA = DATABASE()
            ORDER BY EVENT_OBJECT_TABLE, ACTION_TIMING, EVENT_MANIPULATION, ACTION_ORDER
          SQL

          rows.map do |name, event, table, timing|
            {
              table:,
              name:,
              event:,
              timing:,
              definition: show_create(connection, "SHOW CREATE TRIGGER #{quote_identifier(name)}", 2)
            }
          end
        end
      end
    end
  end
end
