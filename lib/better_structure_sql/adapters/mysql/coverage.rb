# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Objects a dump leaves out, for {Doctor}
      module Coverage
        # Kinds of tables and routines a dump holds; the temporary ones belong to a session
        DUMPED_TABLE_TYPES = ['BASE TABLE', 'SYSTEM VERSIONED', 'VIEW', 'SEQUENCE', 'TEMPORARY'].freeze
        DUMPED_ROUTINE_TYPES = ['PROCEDURE', 'FUNCTION', 'PACKAGE', 'PACKAGE BODY'].freeze

        # Objects the server hides, without an error, from accounts that hold none of these privileges. To see a
        # routine is not to see its body: see #unreadable_routines
        VISIBILITY_PRIVILEGES = {
          'triggers' => %w[TRIGGER],
          'events' => %w[EVENT],
          'stored routines' => ['EXECUTE', 'CREATE ROUTINE', 'ALTER ROUTINE', 'SHOW_ROUTINE', 'SHOW CREATE ROUTINE']
        }.freeze
        private_constant :DUMPED_TABLE_TYPES, :DUMPED_ROUTINE_TYPES, :VISIBILITY_PRIVILEGES

        # Objects of the current database that exist and are not in the dump
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] See {BaseAdapter#fetch_undumped_objects}
        def fetch_undumped_objects(connection)
          undumped_kinds(connection) + undumped_libraries(connection) + undumped_remote_tables(connection) + undumped_views(connection) +
            unreadable_routines(connection) + undumped_triggers(connection) + finished_events(connection) + table_grants(connection)
        end

        # Objects the account of the connection may not see
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Hash<String, String>] Kind of object => privilege that shows it, and where to grant it
        def fetch_hidden_kinds(connection)
          account, role = connection.select_rows('SELECT CURRENT_USER(), CURRENT_ROLE()').first
          # information_schema does not tell which privileges come from a role
          return {} unless [nil, 'NONE'].include?(role)

          privileges = account_privileges(connection, account)
          hidden = VISIBILITY_PRIVILEGES.reject { |_kind, any| privileges.intersect?(any) }
          hidden.to_h { |kind, any| [kind, kind == 'stored routines' ? routine_privilege : "#{any.first} on the database"] }
        end

        private

        def undumped_kinds(connection)
          rows = connection.select_rows(<<~SQL.squish)
            SELECT TABLE_TYPE, TABLE_NAME FROM information_schema.TABLES
            WHERE TABLE_SCHEMA = DATABASE() AND TABLE_TYPE NOT IN (#{quoted_list(connection, DUMPED_TABLE_TYPES)})
            UNION ALL
            SELECT ROUTINE_TYPE, ROUTINE_NAME FROM information_schema.ROUTINES
            WHERE ROUTINE_SCHEMA = DATABASE() AND ROUTINE_TYPE NOT IN (#{quoted_list(connection, DUMPED_ROUTINE_TYPES)})
          SQL
          rows.sort.map { |type, name| { type: type.downcase, name:, reason: 'not supported' } }
        end

        # Libraries for routines in JavaScript. A routine cannot be created before the library it uses.
        def undumped_libraries(connection)
          return [] if mariadb? || !version_at_least?(database_version, '9.2')

          rows = connection.select_rows(<<~SQL.squish)
            SELECT LIBRARY_NAME, EXISTS (
              SELECT 1 FROM information_schema.ROUTINE_LIBRARIES used
              WHERE used.ROUTINE_SCHEMA = DATABASE() AND used.LIBRARY_SCHEMA = DATABASE() AND used.LIBRARY_NAME = libraries.LIBRARY_NAME
            )
            FROM information_schema.LIBRARIES libraries
            WHERE LIBRARY_SCHEMA = DATABASE()
            ORDER BY LIBRARY_NAME
          SQL
          rows.map do |name, used|
            { type: 'library', name:, reason: 'not supported', **(used == 1 ? { error: 'A routine uses it, so a load stops there' } : {}) }
          end
        end

        # Tables {Tables#fetch_tables} skips. Never tell their options, which can hold the password.
        def undumped_remote_tables(connection)
          remote_table_engines(connection).map do |name, engine|
            { type: 'remote table', name:, reason: "engine #{engine}: options that can hold a password are not dumped" }
          end
        end

        # Views {Views#fetch_views} skips
        def undumped_views(connection)
          unloadable_views(connection).map { |view| { type: 'view', **view } }
        end

        # The smallest privilege that shows the body of another account's routine. MariaDB has one of its own from 11.3 on
        def routine_privilege
          return 'SHOW_ROUTINE on *.*' unless mariadb?

          version_at_least?(database_version, '11.3') ? 'SHOW CREATE ROUTINE on the database' : 'SELECT on mysql.proc'
        end

        # Routines of another account that this one may run, change or create, but not read
        def unreadable_routines(connection)
          names = connection.select_values(<<~SQL.squish)
            SELECT ROUTINE_NAME FROM information_schema.ROUTINES
            WHERE ROUTINE_SCHEMA = DATABASE() AND ROUTINE_TYPE IN (#{quoted_list(connection, DUMPED_ROUTINE_TYPES)}) AND ROUTINE_DEFINITION IS NULL
            ORDER BY ROUTINE_NAME
          SQL
          names.map do |name|
            { type: 'routine', name:, reason: 'the server hides its body from this account', error: 'The dump fails when it reads the routine',
              fix: "Grant the account #{routine_privilege}, or dump with another account" }
          end
        end

        # Triggers {Triggers#fetch_triggers} skips
        def undumped_triggers(connection)
          tables = remote_tables(connection)
          return [] if tables.empty?

          names = connection.select_values(<<~SQL.squish)
            SELECT TRIGGER_NAME FROM information_schema.TRIGGERS
            WHERE TRIGGER_SCHEMA = DATABASE() AND EVENT_OBJECT_TABLE IN (#{quoted_list(connection, tables)})
            ORDER BY TRIGGER_NAME
          SQL
          names.map { |name| { type: 'trigger', name:, reason: 'its table is not in the dump' } }
        end

        # Events {Events#fetch_events} skips. The scheduler drops them, so they are only left while it is off.
        def finished_events(connection)
          names = connection.select_values(<<~SQL.squish)
            SELECT EVENT_NAME FROM information_schema.EVENTS
            WHERE EVENT_SCHEMA = DATABASE() AND #{Events::IS_FINISHED}
            ORDER BY EVENT_NAME
          SQL
          names.map { |name| { type: 'finished event', name:, reason: 'the server would not create it again', fix: 'Drop it' } }
        end

        # Grants on tables and columns. A grant on the whole database is how an account gets access
        # at all, so it says nothing about the schema.
        def table_grants(connection)
          count = connection.select_value(<<~SQL.squish).to_i
            SELECT (SELECT COUNT(*) FROM information_schema.TABLE_PRIVILEGES WHERE TABLE_SCHEMA = DATABASE())
                 + (SELECT COUNT(*) FROM information_schema.COLUMN_PRIVILEGES WHERE TABLE_SCHEMA = DATABASE())
          SQL
          return [] if count.zero?

          [{ type: 'grants', name: "on tables and columns: #{count}", reason: 'accounts belong to the server' }]
        end

        # @return [Array<String>] Privileges the account holds on the server or the current database. Whoever may read
        #   every table, or on MariaDB the one that holds the routines, sees the routines as with SHOW_ROUTINE
        def account_privileges(connection, account)
          user, _, host = account.rpartition('@')
          grantee = connection.quote("'#{user}'@'#{host}'")

          connection.select_values(<<~SQL.squish)
            SELECT PRIVILEGE_TYPE FROM information_schema.USER_PRIVILEGES WHERE GRANTEE = #{grantee}
            UNION
            SELECT PRIVILEGE_TYPE FROM information_schema.SCHEMA_PRIVILEGES
            WHERE GRANTEE = #{grantee} AND DATABASE() LIKE TABLE_SCHEMA
            UNION
            SELECT 'SHOW_ROUTINE' FROM information_schema.USER_PRIVILEGES WHERE GRANTEE = #{grantee} AND PRIVILEGE_TYPE = 'SELECT'
            UNION
            SELECT 'SHOW_ROUTINE' FROM information_schema.TABLE_PRIVILEGES
            WHERE GRANTEE = #{grantee} AND TABLE_SCHEMA = 'mysql' AND TABLE_NAME = 'proc' AND PRIVILEGE_TYPE = 'SELECT'
          SQL
        end
      end
    end
  end
end
