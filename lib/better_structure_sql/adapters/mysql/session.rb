# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Session settings SHOW CREATE output depends on, and the text of the queries
      module Session
        # TIMESTAMP values are printed and read in the time zone of the session. A dump holds them in this one,
        # like mysqldump, and sets it around each statement that has any (see {Tables#fetch_tables}).
        DUMP_TIME_ZONE = '+00:00'

        # Runs the introspection of one dump with pinned settings, reading every table definition once
        #
        # Over a client character set other than UTF-8 the server prints some text garbled, in another way than
        # over UTF-8, or not at all.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param _search_path [String] Not used: a MySQL connection has one database
        # @yield Introspection
        # @return [Object] Result of the block
        def with_dump_session(connection, _search_path)
          @foreign_client = !connection.select_value('SELECT @@SESSION.character_set_client').start_with?('utf8')
          names = dump_settings.keys
          saved = names.map { |name| "@dump_#{name} = @@SESSION.#{name}" }
          connection.execute("SET #{(saved + dump_settings.map { |name, value| "SESSION #{name} = #{value}" }).join(', ')}")
          begin
            @table_definitions = read_table_definitions(connection)
            yield
          ensure
            @table_definitions = nil
            @foreign_client = false
            connection.execute("SET #{names.map { |name| "SESSION #{name} = @dump_#{name}" }.join(', ')}")
          end
        end

        private

        # An empty sql_mode turns off ANSI_QUOTES and MariaDB's ORACLE, which change quotes and drop table options
        def dump_settings
          settings = {
            sql_mode: "''", sql_quote_show_create: 1, character_set_client: 'utf8mb4', character_set_results: 'utf8mb4',
            collation_connection: "COLLATION(CONVERT('' USING utf8mb4))"
          }
          return settings if mariadb? # which needs both time zones, see Tables#read_definition

          settings[:time_zone] = "'#{DUMP_TIME_ZONE}'"
          return settings unless version_at_least?(database_version, '8.0.30')

          settings.merge(
            show_create_table_skip_secondary_engine: 0,
            show_create_table_verbosity: 0,
            show_gipk_in_create_table_and_information_schema: 1 # when off, the server hides the primary keys it generated
          )
        end

        # The driver still knows the encoding of its connection, and would convert a UTF-8 string to it or refuse it.
        # Bytes it sends as they are.
        #
        # @param sql [String] Query that names an object
        # @return [String]
        def driver_text(sql)
          @foreign_client ? sql.b : sql
        end

        # @return [String] SQL list of strings. The driver escapes for the encoding of its connection as well; the pinned
        #   sql_mode and character set make {Catalog#quote_string} right in a dump.
        def quoted_list(connection, values)
          values.map { |value| @foreign_client ? driver_text(quote_string(value)) : connection.quote(value) }.join(', ')
        end
      end
    end
  end
end
