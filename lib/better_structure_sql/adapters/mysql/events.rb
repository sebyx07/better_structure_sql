# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Scheduled events
      module Events
        # What SHOW CREATE EVENT writes before the comment and the body
        EVENT_HEADER = /
          \ACREATE\ #{StoredCode::DEFINER_CLAUSE}?EVENT\ #{Catalog::QUOTED_NAME}\ ON\ SCHEDULE
          \ (?:AT\ '[^']*' | EVERY\ (?:'[^']*'|\S+)\ \w+(?<starts>\ STARTS\ '[^']*')?(?:\ ENDS\ '[^']*')?)
          \ ON\ COMPLETION\ (?<dropped>NOT\ )?PRESERVE\ (?<status>ENABLE|DISABLE(?:\ ON\ \w+)?)
        /x

        # Fetch the scheduled events of the current database
        #
        # The dump describes what the server would create, not when it was asked to:
        #
        # - An event without STARTS gets its creation time as STARTS. That value is left out, or
        #   every database would have its own; it stays when ENDS is set, because an ENDS before the
        #   implied start is an error. A STARTS written out as the second of its creation looks the same.
        # - An event that is over (AT or ENDS has passed) and does not preserve itself is not dumped:
        #   the server drops it, or would refuse to create it again. A preserved one is disabled, as
        #   the server does when it creates or completes it.
        # - Timestamps, and NOW() in the body, are in the event's own time zone, which is always written.
        #
        # The statements come from SHOW CREATE, one query per event: the EVENT_DEFINITION of
        # information_schema is not the original body (see {Routines#fetch_functions}).
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of event hashes with :name, :definition (complete statements)
        def fetch_events(connection)
          rows = connection.select_rows(<<~SQL.squish)
            SELECT EVENT_NAME, TIME_ZONE,
              COALESCE(ENDS IS NULL AND STARTS IN (
                CONVERT_TZ(CREATED, @@time_zone, TIME_ZONE), CONVERT_TZ(LAST_ALTERED, @@time_zone, TIME_ZONE)
              ), 0) AS starts_when_created,
              COALESCE(COALESCE(EXECUTE_AT, ENDS) < CONVERT_TZ(UTC_TIMESTAMP(), '+00:00', TIME_ZONE), 0) AS is_over,
              COLLATION_CONNECTION, SQL_MODE
            FROM information_schema.EVENTS
            WHERE EVENT_SCHEMA = DATABASE()
            ORDER BY EVENT_NAME
          SQL

          rows.filter_map do |name, time_zone, starts_when_created, over, *session|
            statement = show_create(connection, "SHOW CREATE EVENT #{quote_identifier(name)}", 3).dup
            statement[EVENT_HEADER, :starts] = '' if starts_when_created == 1
            if over == 1
              next if statement[EVENT_HEADER, :dropped]

              statement[EVENT_HEADER, :status] = 'DISABLE'
            end
            { name:, definition: loadable_statement(statement, { time_zone:, **stored_settings(connection, *session) }) }
          end
        end
      end
    end
  end
end
