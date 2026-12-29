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

        # The name and the comment of a routine or an event, before its body
        PRINTED_NAME = /\ACREATE (?:#{DEFINER_CLAUSE})?(?:AGGREGATE )?(?:FUNCTION|PROCEDURE|EVENT|PACKAGE(?: BODY)?) \K#{Catalog::QUOTED_NAME}/
        PRINTED_COMMENT = /
          \A(?>#{Catalog::SQL_COMMENT}|#{TableDefinition::STRING}|#{Catalog::QUOTED_NAME}|(?!COMMENT\ ').)*+
          COMMENT\ \K#{TableDefinition::STRING}
        /mx

        # Without ";" and whitespace at the end
        STATEMENT = /\A.*[^;\s]/m

        # As the servers escape a comment
        COMMENT_ESCAPES = { "'" => "''", '\\' => '\\\\', "\0" => '\0', "\n" => '\n', "\r" => '\r' }.freeze
        private_constant :PRINTED_NAME, :PRINTED_COMMENT, :STATEMENT, :COMMENT_ESCAPES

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
          @stored_collations = @skipped_views = nil
          super
        end

        private

        # Sets the collation most of the code was created under; {#stored_settings} writes the exceptions
        #
        # Nothing for code that has the server's default, which is what SchemaLoader starts from.
        #
        # @return [Array<String>] SQL statements
        def stored_code_settings(connection)
          collation = usual_collation(connection)
          collation == default_collation_connection(connection) ? [] : ["SET collation_connection = #{quote_string(collation)};"]
        end

        # The CREATE statement of a routine, trigger or event as its author wrote it
        #
        # The servers drop ";" and whitespace at the end of a statement before they store its body, but not in front of
        # a comment. The query log tag that Rails adds in development is one, so both can be left over once it is gone.
        #
        # @param show [String] SHOW CREATE statement
        # @param column [Integer] See {Catalog#show_create}
        # @param sql_mode [String] The one stored with the object
        # @return [String] CREATE statement without a trailing ";"
        def stored_statement(connection, show, column, sql_mode)
          QueryLogTags.strip(show_create(connection, show, column), dialect: :mysql, sql_mode:)[STATEMENT]
        end

        # Complete the CREATE statement of a routine, trigger or event so that a load gives it the meaning it has now
        #
        # The DEFINER is left out: the account may not exist where the dump is loaded. The code then runs with
        # the rights of the account that loads it.
        #
        # @param statement [String] CREATE statement without a trailing ";"
        # @param settings [Hash<Symbol, String>] Session variables the statement depends on, see {#stored_settings}
        # @return [String] Statement ending in ";", between two SET statements when it depends on any setting
        def loadable_statement(statement, settings)
          in_session(terminate(statement.sub(/\ACREATE \K#{DEFINER_CLAUSE}/o, '')), settings)
        end

        # The statement of a routine or an event with its name and comment as they are in the catalog
        #
        # SHOW CREATE converts both once too often when they came over a connection of another character set than
        # UTF-8, and it escapes the comment also for a sql_mode that has no escapes.
        #
        # @param statement [String] Text from SHOW CREATE
        # @param comment [String] Comment of the object, empty without one
        # @return [String]
        def with_catalog_text(statement, name, comment, sql_mode)
          statement = statement.sub(PRINTED_NAME) { |printed| requote(printed, name) }
          return statement if comment.empty?

          escapes = sql_mode.include?('NO_BACKSLASH_ESCAPES') ? COMMENT_ESCAPES.slice("'") : COMMENT_ESCAPES
          statement.sub(PRINTED_COMMENT) { "'#{comment.gsub(Regexp.union(escapes.keys), escapes)}'" }
        end

        # Session settings of one object that differ from what the dump counts on
        #
        # The sql_mode is compared with the one a load sets, never with the current session's: the
        # same schema gives the same dump on every connection.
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

        # Only what the dump holds counts, or the header would be another one after a load
        #
        # @return [Hash<String, Integer>] Connection collation => number of views, routines, triggers and events
        def stored_collations(connection)
          @stored_collations ||= connection.select_rows(<<~SQL.squish).to_h
            SELECT COLLATION_CONNECTION, COUNT(*) FROM (
              SELECT COLLATION_CONNECTION FROM information_schema.VIEWS
              WHERE TABLE_SCHEMA = DATABASE()#{" AND TABLE_NAME NOT IN (#{quoted_list(connection, skipped_views(connection))})" if skipped_views(connection).any?}
              UNION ALL SELECT COLLATION_CONNECTION FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = DATABASE()
              UNION ALL SELECT COLLATION_CONNECTION FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = DATABASE()
              UNION ALL SELECT COLLATION_CONNECTION FROM information_schema.EVENTS WHERE EVENT_SCHEMA = DATABASE() AND NOT (#{Events::IS_FINISHED})
            ) code
            GROUP BY COLLATION_CONNECTION
            ORDER BY COLLATION_CONNECTION
          SQL
        end

        # @return [String] What "encoding: utf8mb4" without a "collation:" gives a connection to this server
        def default_collation_connection(connection)
          @default_collation_connection ||= connection.select_value("SELECT COLLATION(CONVERT('' USING utf8mb4))")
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
