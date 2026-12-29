# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Session settings that make introspection deterministic and fast
      module Session
        # The deparse functions (pg_get_viewdef, pg_get_expr, format_type, ...) print according to
        # the session. These are the values of a default Rails session, so its dump never changes.
        OUTPUT_SETTINGS = {
          quote_all_identifiers: 'off',
          standard_conforming_strings: 'on',
          DateStyle: 'ISO, MDY',
          IntervalStyle: 'iso_8601', # set by Rails on every connection
          TimeZone: 'UTC',
          extra_float_digits: '1',
          bytea_output: 'hex',
          row_security: 'off' # raise when a policy hides rows of schema_migrations
        }.freeze

        # A dump is one long transaction of heavy catalog queries. Limits meant for web requests
        # would cancel it, and compiling the queries (jit) costs more than it saves: with 5,000
        # tables, three of them took 20 seconds instead of 7.
        EXECUTION_SETTINGS = {
          jit: 'off',
          statement_timeout: '0',
          idle_in_transaction_session_timeout: '0',
          transaction_timeout: '0' # PostgreSQL 17+
        }.freeze

        # Where the locks of a fetch are rolled back to (see {LockRelease})
        FETCH_SAVEPOINT = 'better_structure_sql_fetch'

        private_constant :OUTPUT_SETTINGS, :EXECUTION_SETTINGS

        # Runs the introspection of one dump read-only, with pinned settings and, unless a
        # transaction is already open, on one snapshot of the catalog
        #
        # Only rows come from the snapshot: the deparse functions always read the current catalog,
        # so an object dropped while the dump runs can still end it with an error.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param search_path [String] Search path the dump is loaded with
        # @yield Introspection
        # @return [Object] Result of the block
        def with_dump_session(connection, search_path)
          with_utf8_client(connection) do
            result = nil
            isolation = :repeatable_read unless connection.transaction_open?
            connection.transaction(requires_new: true, isolation:) do
              connection.execute(dump_session_sql(connection, search_path))
              @dumping = true
              result = yield
              # The settings last until the end of the transaction. Rolling back also undoes them
              # when this is only a savepoint inside the caller's transaction.
              raise ActiveRecord::Rollback
            ensure
              @dumping = false
              @sequence_rows = nil
            end
            result
          end
        end

        # Reads and writes UTF-8, the encoding the dump header declares. The driver keeps its own copy of
        # the client encoding and converts text to it, so a SET in the dump or among the settings is not enough.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @yield Dump or load
        # @return [Object] Result of the block
        def with_utf8_client(connection)
          encoding = connection.select_value('SHOW client_encoding')
          return yield if encoding == 'UTF8'

          client = connection.raw_connection
          begin
            client.set_client_encoding('UTF8')
            yield
          ensure
            client.set_client_encoding(encoding)
          end
        end

        private

        # Statements that pin the session until the end of the transaction
        #
        # What the dump leaves unqualified is looked up on the path it is loaded with. "$user" is
        # left out because it depends on who dumps, and temporary tables go last so that they
        # cannot hide a table; either way names are only printed with a schema more often.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param search_path [String] Search path the dump is loaded with
        # @return [String] SQL statements
        def dump_session_sql(connection, search_path)
          settings = OUTPUT_SETTINGS.merge(EXECUTION_SETTINGS).map do |name, value|
            "(#{connection.quote(name.to_s)}, #{connection.quote(value)})"
          end

          <<~SQL
            SET TRANSACTION READ ONLY;
            SET LOCAL search_path TO #{search_path};
            SELECT set_config('search_path', array_to_string(
              array_remove(string_to_array(current_setting('search_path'), ', '), '"$user"') || 'pg_temp'::text, ', '), true);
            SELECT set_config(name, value, true) FROM (VALUES #{settings.join(', ')}) AS pinned (name, value)
            WHERE current_setting(name, true) IS NOT NULL;
            SAVEPOINT #{FETCH_SAVEPOINT};
          SQL
        end
      end

      # Keeps the locks of a dump from piling up in its one transaction
      #
      # Printing a query (of a view, a rule, a policy, a BEGIN ATOMIC body) locks every relation it
      # reads until the transaction ends, and a default server has room for about 6,400 locks of all
      # sessions together. Rolling back to a savepoint gives them back and keeps the snapshot, so a dump
      # holds the locks of one fetch at most, as it would without a transaction.
      module LockRelease
        %i[fetch_functions fetch_views fetch_materialized_views fetch_rules fetch_policies].each do |fetch|
          define_method(fetch) do |connection|
            super(connection).tap { connection.execute("ROLLBACK TO SAVEPOINT #{Session::FETCH_SAVEPOINT}") if @dumping }
          end
        end
      end
    end
  end
end
