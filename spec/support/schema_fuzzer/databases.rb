# frozen_string_literal: true

require_relative '../deparse_judge'
require_relative '../postgresql_catalog'

module SchemaFuzzer
  # A source database for the generated schema and an empty target to load its dump into
  class Databases
    # Runs the block with the source or the target as ActiveRecord::Base.connection
    def with(role, &) = ActiveRecord::Base.connected_to(role: :"#{self.class.name}_#{role}", &)

    def connection(role) = with(role) { ActiveRecord::Base.connection }

    # @return [String, nil] The server's error when it rejects the statement
    def execute(sql)
      connection(:source).execute(sql)
      nil
    rescue ActiveRecord::StatementInvalid => e
      e.message.lines.first.chomp
    end

    private

    # clobber: a new pool, and with it an empty in-memory database, also for the configuration in use
    def establish(role, config)
      with(role) { ActiveRecord::Base.connection_handler.establish_connection(config, clobber: true) }
    end
  end

  # Two PostgreSQL databases on the server of the current connection
  class PostgresqlDatabases < Databases
    ROLES = %i[source target].freeze
    # Session settings a dump must not depend on
    HOSTILE_SETTINGS = { 'search_path' => 'pg_catalog', 'DateStyle' => 'German, DMY', 'IntervalStyle' => 'sql_standard', 'TimeZone' => 'Asia/Kolkata',
                         'extra_float_digits' => '-5', 'bytea_output' => 'escape', 'quote_all_identifiers' => 'on', 'xmloption' => 'document' }.freeze

    def initialize
      super
      @server = ActiveRecord::Base.connection
      base = ActiveRecord::Base.connection_db_config.configuration_hash
      @names = {} # only what this run has created, and therefore drops
      ROLES.each do |role|
        name = "bss_fuzz_#{role}_#{SecureRandom.hex(6)}"
        @server.create_database(name)
        @names[role] = name
        establish(role, base.merge(database: name))
        # Nothing here has to survive a crash, and compiling the catalog queries takes longer than running them
        connection(role).execute('SET synchronous_commit TO off; SET jit TO off')
      end
    rescue ActiveRecord::ActiveRecordError
      close
      raise
    end

    def schema(seed, **) = PostgresqlSchema.new(seed, server_version:, **) { |sql| execute(sql) }

    def server_version = @server_version ||= @server.select_value('SHOW server_version_num').to_i

    def reset
      elsewhere = PostgresqlBystanders::ELSEWHERE
      ROLES.each do |role|
        connection(role).execute(<<~SQL)
          DISCARD TEMP;
          DROP SCHEMA IF EXISTS public, #{elsewhere} CASCADE;
          DROP FOREIGN DATA WRAPPER IF EXISTS #{elsewhere} CASCADE;
          CREATE SCHEMA public;
          RESET search_path
        SQL
      end
    end

    def hostile_session
      session = connection(:source)
      previous = HOSTILE_SETTINGS.keys.index_with { |name| session.select_value("SHOW #{name}") }
      configure(session, HOSTILE_SETTINGS)
      yield
    ensure
      configure(session, previous)
    end

    def fingerprint(role) = PostgresqlCatalog.fingerprint(connection(role))

    # The loader leaves a materialized view empty when its query fails, and only logs it. The tables are
    # empty here in both databases: a query that runs in the source fails only when the order is wrong.
    # It may not run there any more, after the rename of a table that a function names in its text.
    #
    # @return [Array<String>] Materialized views the load could not fill
    def unfilled_views
      source, target = ROLES.map { |role| connection(role).select_values("SELECT relname FROM pg_class WHERE relkind = 'm' AND NOT relispopulated ORDER BY relname") }
      (target - source).select { |name| execute("REFRESH MATERIALIZED VIEW public.#{@server.quote_column_name(name)}").nil? }
    end

    # @return [Array<String>] Expressions of the source that the dump gives another meaning
    def changed_meanings = DeparseJudge.violations(connection(:source))

    def close
      @names.each do |role, name|
        with(role) { ActiveRecord::Base.remove_connection }
        drop(name)
      end
    end

    private

    # FORCE: a failed setup may have left a session behind
    def drop(name) = @server.execute("DROP DATABASE #{@server.quote_table_name(name)} WITH (FORCE)")

    def configure(session, settings)
      settings.each { |name, value| session.select_value("SELECT set_config(#{session.quote(name)}, #{session.quote(value)}, false)") }
    end
  end

  # Two in-memory SQLite databases
  class SqliteDatabases < Databases
    def schema(seed, **) = SqliteSchema.new(seed, **) { |sql| execute(sql) }

    def reset
      %i[source target].each { |role| establish(role, adapter: 'sqlite3', database: ':memory:') }
    end

    # No session setting changes how SQLite stores a statement
    def hostile_session = yield

    def fingerprint(role)
      connection(role).select_rows('SELECT type, name, tbl_name, sql FROM sqlite_master WHERE name NOT GLOB \'sqlite_stat*\'').map(&:inspect).sort +
        %w[user_version application_id].map { |name| "#{name} #{connection(role).select_value("PRAGMA #{name}")}" }
    end

    # SQLite has no materialized views
    def unfilled_views = []

    # The dump copies the text of every statement
    def changed_meanings = []

    def close
      %i[source target].each { |role| with(role) { ActiveRecord::Base.remove_connection } }
    end
  end
end
