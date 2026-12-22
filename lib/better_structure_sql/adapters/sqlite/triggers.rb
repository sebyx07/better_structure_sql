# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Sqlite
      # Triggers
      module Triggers
        # First word after the trigger name => timing; without one the timing is BEFORE
        TRIGGER_TIMINGS = { 'AFTER' => 'AFTER', 'INSTEAD' => 'INSTEAD OF' }.freeze

        TRIGGER_EVENTS = %w[INSERT UPDATE DELETE].freeze

        # In creation order. tbl_name is spelled as in the trigger, which may differ in case from the
        # name of the table or view: that comes from its own row
        TRIGGERS_SQL = <<~SQL
          SELECT t.name, r.name, t.sql
          FROM sqlite_master t
          JOIN sqlite_master r ON r.type IN ('table', 'view') AND r.name = t.tbl_name COLLATE NOCASE
          WHERE t.type = 'trigger'
          ORDER BY t.rowid
        SQL
        private_constant :TRIGGERS_SQL

        # Fetch all triggers from the database, by table and name
        #
        # Triggers with the same table, timing and event fire in the reverse of their
        # creation order: those are returned in creation order.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of trigger hashes with :schema, :name, :table_name, :timing, :event, :definition
        def fetch_triggers(connection)
          triggers = connection.select_rows(TRIGGERS_SQL).map { |row| build_trigger(*row) }
          created = triggers.group_by { |trigger| firing_moment(trigger) }

          triggers.sort_by { |trigger| trigger.values_at(:table_name, :name) }
                  .map { |trigger| created.fetch(firing_moment(trigger)).shift }
        end

        private

        # @return [Hash] Trigger hash with parsed timing and event
        def build_trigger(name, table_name, sql)
          tokens = sql_tokens(sql)
          # After CREATE TRIGGER <name>
          words = code_positions(tokens).drop(3).map { |position| tokens[position].upcase }

          {
            schema: 'main',
            name:,
            table_name:,
            timing: TRIGGER_TIMINGS.fetch(words.first, 'BEFORE'),
            event: words.find { |word| TRIGGER_EVENTS.include?(word) },
            definition: sql
          }
        end

        def firing_moment(trigger)
          trigger.values_at(:table_name, :timing, :event)
        end
      end
    end
  end
end
