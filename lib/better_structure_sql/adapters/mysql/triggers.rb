# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Triggers in firing order
      module Triggers
        # Atomic: a comment never ends later than at its first end
        COMMENT = %r{(?>/\*.*?\*/|(?:\#|--(?=\s))[^\n]*)}m
        SPACE = /(?:\s|#{COMMENT})/

        # Everything before the body of a trigger
        TRIGGER_HEADER = /\A(?>#{COMMENT}|#{Catalog::QUOTED_NAME}|.)*?\bFOR#{SPACE}+EACH#{SPACE}+ROW\b/mi

        # A comment, or a name with the dot that makes it a qualifier
        HEADER_TOKEN = /#{COMMENT}|(?:#{Catalog::QUOTED_NAME}|[[:word:]$]+)(?<dot>#{SPACE}*\.#{SPACE}*)?/

        # Fetch all triggers from the current database
        #
        # Triggers sharing a table, timing and event are returned in firing order
        # (ACTION_ORDER) so that re-creating them in dump order keeps that order;
        # both servers drop FOLLOWS and PRECEDES from the statement.
        #
        # The statements come from SHOW CREATE, one query per trigger: the ACTION_STATEMENT of
        # information_schema is not the original body (see {Routines#fetch_functions}).
        #
        # Triggers on tables the dump leaves out are left out too.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of trigger hashes with :table_name, :name, :event, :timing,
        #   :definition (complete statements)
        def fetch_triggers(connection)
          rows = connection.select_rows(<<~SQL.squish)
            SELECT TRIGGER_NAME, EVENT_MANIPULATION, EVENT_OBJECT_TABLE, ACTION_TIMING, COLLATION_CONNECTION, SQL_MODE
            FROM information_schema.TRIGGERS
            WHERE TRIGGER_SCHEMA = DATABASE()
            ORDER BY EVENT_OBJECT_TABLE, ACTION_TIMING, EVENT_MANIPULATION, ACTION_ORDER, TRIGGER_NAME
          SQL

          remote = remote_tables(connection)
          rows = rows.reject { |row| remote.include?(row[2]) }

          in_name_order(rows) { |row| row[2] }.map do |name, event, table_name, timing, *session|
            statement = without_qualifiers(show_create(connection, "SHOW CREATE TRIGGER #{quote_identifier(name)}", 2))
            { table_name:, name:, event:, timing:, definition: loadable_statement(statement, stored_settings(connection, *session)) }
          end
        end

        private

        # MariaDB returns the header as it was typed. A trigger always lives in the database of its
        # table, so "app.trigger ON app.table" can only name the dumped database, which a load must not need.
        def without_qualifiers(statement)
          statement.sub(TRIGGER_HEADER) do |header|
            header.gsub(HEADER_TOKEN) { |token| Regexp.last_match[:dot] ? '' : token }
          end
        end
      end
    end
  end
end
