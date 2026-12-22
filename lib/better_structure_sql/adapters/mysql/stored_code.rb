# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # What routines, triggers, events and views take from the session that creates them
      #
      # The server stores the sql_mode and the connection collation (the character set and collation
      # of literals) with the code and applies them whenever it runs. A dump writes them where a
      # load would not bring them by itself.
      module StoredCode
        # The account the code runs as (a MariaDB role has no host)
        DEFINER_CLAUSE = /DEFINER=#{Catalog::QUOTED_NAME}(?:@#{Catalog::QUOTED_NAME})? /

        # sql_mode of a server nobody configured
        MYSQL_DEFAULT_SQL_MODE = %w[
          ONLY_FULL_GROUP_BY STRICT_TRANS_TABLES NO_ZERO_IN_DATE NO_ZERO_DATE ERROR_FOR_DIVISION_BY_ZERO NO_ENGINE_SUBSTITUTION
        ].freeze
        MARIADB_DEFAULT_SQL_MODE = %w[STRICT_TRANS_TABLES ERROR_FOR_DIVISION_BY_ZERO NO_AUTO_CREATE_USER NO_ENGINE_SUBSTITUTION].freeze

        # Flags ActiveRecord adds to the sql_mode of its connections
        RAILS_SQL_MODE = %w[STRICT_ALL_TABLES NO_AUTO_VALUE_ON_ZERO].freeze

        # The sql_mode a dump counts on where it sets none: what a Rails connection to an unconfigured server has.
        # A load has to run under it, or an application with a mode of its own would pass that on to every object.
        #
        # @return [String]
        def load_sql_mode
          (default_sql_mode + RAILS_SQL_MODE).join(',')
        end

        # @return [Object] Result of the block; the code may have changed since the last dump
        def with_dump_session(...)
          @stored_collations = nil
          super
        end

        # Sets the collation most of the code was created under; {#stored_settings} writes the exceptions
        #
        # Nothing for an ordinary Rails database, whose code and connections have the server's default.
        # The connection counts because it is configured like the one that loads the dump: with a
        # "collation:" in database.yml it would pass that on to code that has the default.
        #
        # @return [String, nil] SQL statement
        def dump_header
          return if stored_collations(connection).empty?

          collation = usual_collation(connection)
          in_use = [collation, connection.select_value('SELECT @@SESSION.collation_connection')]
          "SET collation_connection = #{quote_string(collation)};" unless in_use.uniq == [default_collation_connection(connection)]
        end

        private

        # Complete the CREATE statement of a routine, trigger or event so that a load gives it the meaning it has now
        #
        # The DEFINER is left out: the account may not exist where the dump is loaded.
        #
        # @param statement [String] CREATE statement without a trailing ";"
        # @param settings [Hash<Symbol, String>] Session variables the statement depends on, see {#stored_settings}
        # @return [String] Statement ending in ";", between two SET statements when it depends on any setting
        def loadable_statement(statement, settings)
          in_session(terminate(statement.sub(/\ACREATE \K#{DEFINER_CLAUSE}/o, '')), settings)
        end

        # Session settings of one object that differ from what the dump counts on
        #
        # The sql_mode is compared with the one a load sets, never with the current session's: the
        # same schema gives the same dump on every connection.
        #
        # sql_mode stays last: SqlLexer finds the end of a package by the SET that restores it.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param sql_mode [String, nil] nil for views, which are stored parsed
        # @return [Hash<Symbol, String>] Session variable => value
        def stored_settings(connection, collation_connection, sql_mode = nil)
          settings = {}
          settings[:collation_connection] = collation_connection unless collation_connection == usual_collation(connection)
          settings[:sql_mode] = sql_mode unless sql_mode.nil? || sql_mode.split(',').sort == load_sql_mode.split(',').sort
          settings
        end

        def default_sql_mode
          mariadb? ? MARIADB_DEFAULT_SQL_MODE : MYSQL_DEFAULT_SQL_MODE
        end

        # Only utf8mb4 qualifies: the header applies to tables too, and a literal loses the
        # characters that the character set of the connection lacks
        #
        # @return [String] Collation of most of the code, the server's default when there is no majority
        def usual_collation(connection)
          default = default_collation_connection(connection)
          counts = stored_collations(connection).select { |name, _| name.start_with?('utf8mb4_') }
          counts.max_by { |name, count| [count, name == default ? 1 : 0, name] }&.first || default
        end

        # @return [Hash<String, Integer>] Connection collation => number of views, routines, triggers and events
        def stored_collations(connection)
          @stored_collations ||= connection.select_rows(<<~SQL.squish).to_h
            SELECT COLLATION_CONNECTION, COUNT(*) FROM (
              SELECT COLLATION_CONNECTION FROM information_schema.VIEWS WHERE TABLE_SCHEMA = DATABASE()
              UNION ALL SELECT COLLATION_CONNECTION FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = DATABASE()
              UNION ALL SELECT COLLATION_CONNECTION FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = DATABASE()
              UNION ALL SELECT COLLATION_CONNECTION FROM information_schema.EVENTS WHERE EVENT_SCHEMA = DATABASE()
            ) code
            GROUP BY COLLATION_CONNECTION
            ORDER BY COLLATION_CONNECTION
          SQL
        end

        # @return [String] What "encoding: utf8mb4" without a "collation:" gives a connection to this server
        def default_collation_connection(connection)
          @default_collation_connection ||= connection.select_value("SELECT COLLATION(CONVERT('' USING utf8mb4))")
        end

        # Rows in the byte order of a name, which is how MySQL sorts them unless lower_case_table_names is set.
        # MariaDB has one order whatever that setting is.
        #
        # @yield [row] Returns the name
        def in_name_order(rows)
          return rows if mariadb?

          rows.sort_by.with_index { |row, index| [yield(row), index] }
        end

        # A body may end in a line comment, which would swallow a ";" on the same line. Whether "#" or "--"
        # is one there depends on every line before it, and a line break never hurts.
        def terminate(statement)
          "#{statement}#{"\n" if statement.lines.last.match?(/#|--/)};"
        end
      end
    end
  end
end
