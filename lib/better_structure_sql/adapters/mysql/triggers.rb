# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Triggers in firing order
      module Triggers
        SPACE = /(?:\s|#{Catalog::SQL_COMMENT})/

        # Everything before the body of a trigger
        TRIGGER_HEADER = /\A(?>#{Catalog::SQL_COMMENT}|#{Catalog::QUOTED_NAME}|.)*?\bFOR#{SPACE}+EACH#{SPACE}+ROW\b/mi

        # A comment, or a name with the dot that makes it a qualifier
        HEADER_TOKEN = /#{Catalog::SQL_COMMENT}|(?:#{Catalog::QUOTED_NAME}|[[:word:]$]+)(?<dot>#{SPACE}*\.#{SPACE}*)?/

        # The two names MySQL writes before the body of a trigger
        PRINTED_NAMES = /
          \A(?<start>CREATE\ (?:#{StoredCode::DEFINER_CLAUSE})?TRIGGER\ )(?<name>#{Catalog::QUOTED_NAME})
          (?<event>\ \w+\ \w+\ ON\ )(?<table>#{Catalog::QUOTED_NAME})(?=\ FOR\ EACH\ ROW)
        /x
        # The order of the triggers of one table
        TIMINGS = %w[BEFORE AFTER].freeze
        EVENTS = %w[INSERT UPDATE DELETE].freeze
        private_constant :PRINTED_NAMES, :TIMINGS, :EVENTS

        # Fetch all triggers from the current database
        #
        # Triggers sharing a table, timing and event are returned in firing order
        # (ACTION_ORDER) so that re-creating them in dump order keeps that order;
        # both servers drop FOLLOWS and PRECEDES from the statement. A trigger for several events,
        # which MariaDB 12 has, counts among those of its first one: "INSERT,UPDATE".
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
            SELECT TRIGGER_NAME, EVENT_MANIPULATION, EVENT_OBJECT_TABLE, ACTION_TIMING, COLLATION_CONNECTION, SQL_MODE, ACTION_ORDER
            FROM information_schema.TRIGGERS
            WHERE TRIGGER_SCHEMA = DATABASE()
          SQL

          remote = remote_tables(connection)
          rows = rows.reject { |row| remote.include?(row[2]) }
          rows = rows.sort_by do |row|
            name, event, table_name, timing = row
            [table_name, TIMINGS.index(timing), EVENTS.index(event[/\w+/]), row.last, name]
          end

          rows.map do |name, event, table_name, timing, *stored|
            collation, sql_mode = stored
            statement = stored_statement(connection, "SHOW CREATE TRIGGER #{quote_identifier(name)}", 2, sql_mode)
            statement = mariadb? ? without_qualifiers(statement) : with_catalog_names(statement, name, table_name)
            { table_name:, name:, event:, timing:, definition: loadable_statement(statement, stored_settings(connection, collation, sql_mode)) }
          end
        end

        private

        # MySQL writes the header itself, and both names in the wrong character set when they came over a connection of
        # another one than UTF-8
        def with_catalog_names(statement, name, table_name)
          statement.sub(PRINTED_NAMES) do
            printed = Regexp.last_match
            "#{printed[:start]}#{requote(printed[:name], name)}#{printed[:event]}#{requote(printed[:table], table_name)}"
          end
        end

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
