# frozen_string_literal: true

module BetterStructureSql
  # Loads a schema file or a multi-file schema directory into the database
  #
  # The dump is split into statements, so a failure names the file, the line and
  # the statement. What a failed load leaves behind depends on the database:
  #
  # * PostgreSQL: nothing, up to STATEMENTS_PER_TRANSACTION statements. Longer loads are committed in parts.
  # * SQLite: nothing but the settings of the PRAGMAs the dump starts with.
  # * MySQL: everything before the failing statement, because it commits after each DDL statement.
  class SchemaLoader
    # Raised when a schema is missing or one of its statements fails (the cause is ActiveRecord's exception)
    class LoadError < Error; end

    # PostgreSQL locks every object a transaction creates until it ends. A few thousand tables in one
    # transaction exhaust the lock table of a server with default settings ("out of shared memory").
    STATEMENTS_PER_TRANSACTION = 500

    # What a load sets on a MySQL connection, or hand-written SQL usually does: SET NAMES (collation_connection
    # includes character_set_connection), checks. A dump names what else it sets, see {#mysql_session_variables}.
    MYSQL_SESSION_VARIABLES = %w[
      sql_mode time_zone character_set_client character_set_results collation_connection foreign_key_checks unique_checks
    ].freeze
    private_constant :MYSQL_SESSION_VARIABLES

    # Longest part of a failing statement's first line shown in the error
    MAX_EXCERPT_LENGTH = 200

    # Table names shown in the error about a database that is not empty
    MAX_NAMED_TABLES = 5

    CREATE_TABLE = /\ACREATE (?:UNLOGGED )?TABLE IF NOT EXISTS (?:"(?<name>(?:[^"]|"")+)"|`(?<name>(?:[^`]|``)+)`|(?<name>\w+))(?!["`\w]*\.)/
    private_constant :MAX_NAMED_TABLES, :CREATE_TABLE

    # A statement and the file it was read from
    SourceStatement = Data.define(:path, :line, :text)
    private_constant :SourceStatement

    # Checksum Rails keeps as schema_sha1 to tell whether a database matches its schema
    #
    # @param path [String] Schema file or directory
    # @return [String] SHA1 of the file, or of every SQL file of the directory in path order
    def self.schema_sha1(path)
      files = File.directory?(path) ? Dir.glob(File.join(path, '**', '*.sql')) : [path]
      OpenSSL::Digest::SHA1.hexdigest(files.map { |file| File.read(file) }.join("\n"))
    end

    # The SQL files of a schema directory in load order: the header, then the numbered
    # directories and the files in them, both in byte order of their names
    #
    # @param directory [Pathname, String] Schema directory
    # @return [Array<String>] Paths relative to the directory
    def self.sql_files(directory)
      Dir.glob('_header.sql', base: directory) +
        Dir.glob('[0-9]*_*/*.sql', base: directory).sort_by { |file| file.split('/') }
    end

    # What a load reads from a directory, as one text
    #
    # @param directory [Pathname, String] Schema directory
    # @return [String] SQL with the same statements
    def self.read_directory(directory)
      sql_files(directory).map { |file| terminated(File.read(File.join(directory, file))) }.join("\n\n")
    end

    # A hand-written file may lack the last ";". The first statement of the next file would then belong to it.
    # Whether a ";" behind a comment sign ends anything is not worth finding out: another one never hurts.
    def self.terminated(sql)
      last_line = sql.rstrip.lines.last.to_s
      last_line.empty? || last_line.match?(/\A(?!.*(?:--|#|\*)).*;\z/) ? sql : "#{sql}\n;"
    end
    private_class_method :terminated

    attr_reader :config

    def initialize(config = BetterStructureSql.configuration)
      @config = config
    end

    # Loads a schema file or directory into the current database
    #
    # The connection keeps the session settings (search_path, ...) it had before.
    #
    # @param path [String, nil] Path to schema file or directory (defaults to config.output_path)
    # @return [void]
    # @raise [LoadError] If there is no schema at the path or a statement fails
    def load(path = nil)
      full_path = Rails.root.join(path || config.output_path)

      Instrumentation.instrument(:load, path: full_path.to_s) do |event|
        if full_path.file? && full_path.extname == '.rb'
          # Not load_schema_current: that one loads the file into every database of the environment
          ActiveRecord::Tasks::DatabaseTasks.load_schema(ActiveRecord::Base.connection_db_config, :ruby, full_path.to_s)
        else
          load_sql(sql_files(full_path), event)
        end
      end

      Rails.logger&.debug { "Schema loaded from #{full_path}" }
    end

    # Loads the schema, then records the environment and the schema checksum in
    # ar_internal_metadata, as Rails' own schema load does. Without the environment
    # Rails refuses to drop or purge the database later (NoEnvironmentInSchemaError).
    #
    # @param path [String, nil] Path to schema file or directory (defaults to config.output_path)
    # @return [void]
    def load_and_record(path = nil)
      path ||= config.output_path
      load(path)

      schema_sha1 = self.class.schema_sha1(Rails.root.join(path).to_s)
      internal_metadata.create_table_and_set_flags(ActiveRecord::Base.connection_db_config.env_name, schema_sha1)
    end

    private

    # Rails 7.2 moved internal_metadata from the connection to the pool
    def internal_metadata
      pool = ActiveRecord::Base.connection_pool
      pool.respond_to?(:internal_metadata) ? pool.internal_metadata : BetterStructureSql.connection.internal_metadata
    end

    def load_sql(files, event)
      connection = BetterStructureSql.connection
      dialect = dialect_of(connection)
      statements = files.flat_map { |file| read_statements(file, dialect) }
      event.update(file_count: files.size, statement_count: statements.size)
      refuse_existing_tables(connection, statements)
      execute(connection, dialect, statements)
    end

    # A dump says CREATE TABLE IF NOT EXISTS. A table that exists would stay as it is, and the versions of the
    # migrations that change it would be recorded as run. Rails creates its own two tables before some loads.
    def refuse_existing_tables(connection, statements)
      created = statements.filter_map { |statement| statement.text[CREATE_TABLE, :name]&.gsub(/(["`])\1/, '\1') }
      rails_tables = [ActiveRecord::Base.schema_migrations_table_name, ActiveRecord::Base.internal_metadata_table_name]
      existing = created.intersection(connection.tables) - rails_tables
      return if existing.empty?

      raise LoadError, "The database has tables of this schema already: #{existing.first(MAX_NAMED_TABLES).join(', ')}#{' ...' if existing.size > MAX_NAMED_TABLES}. " \
                       'A schema loads into an empty database (rails db:drop db:create db:schema:load). To update this one, run rails db:migrate'
    end

    def dialect_of(connection)
      case connection.adapter_name
      when /sqlite/i then :sqlite
      when /mysql|trilogy/i then :mysql
      else :postgresql
      end
    end

    def sql_files(path)
      return [path.to_s] if path.file?
      raise LoadError, "Schema path not found: #{path}" unless path.directory?

      files = self.class.sql_files(path).map { |file| path.join(file).to_s }
      raise LoadError, "No SQL files in #{path}" if files.empty?

      files
    end

    def read_statements(file, dialect)
      SqlLexer.new(File.read(file), dialect:).statements.map do |statement|
        SourceStatement.new(path: file, line: statement.line, text: statement.text)
      end
    end

    def execute(connection, dialect, statements)
      without_query_transformers do
        case dialect
        when :postgresql then adapter(connection, dialect).with_utf8_client(connection) { execute_in_batches(connection, statements) }
        when :sqlite then execute_in_transaction(connection, statements)
        else with_mysql_session(connection, statements) { |binary| execute_each(connection, statements, binary:) }
        end
      end
    end

    # Not config.adapter, which is about the primary database: any other one is loaded here as well
    def adapter(connection, dialect)
      Adapters::Registry.adapter_for(connection, adapter_override: dialect)
    end

    # One round trip per batch instead of one per statement
    def execute_in_batches(connection, statements)
      restoring_session_settings(connection) do
        statements.each_slice(STATEMENTS_PER_TRANSACTION) { |batch| execute_batch(connection, batch) }
      end
    end

    # PostgreSQL tells the position of some errors only. A failed batch is rolled back,
    # so running it again one statement at a time finds the statement that fails.
    def execute_batch(connection, batch)
      connection.transaction(requires_new: true) do
        # The line break ends a comment after a last statement without ";"
        connection.execute(batch.map(&:text).join("\n;\n"))
      end
    rescue ActiveRecord::ConnectionFailed
      raise
    rescue ActiveRecord::StatementInvalid
      connection.transaction(requires_new: true) { execute_each(connection, batch) }
    end

    # One transaction: atomic, and one sync to disk instead of one per statement.
    # SQLite ignores or refuses several PRAGMAs and VACUUM (which applies PRAGMA auto_vacuum to a
    # database that has a page already) inside a transaction, so those at the start go before it.
    def execute_in_transaction(connection, statements)
      settings = statements.take_while { |statement| statement.text.match?(/\A(?:PRAGMA|VACUUM)\b/i) }

      execute_each(connection, settings)
      connection.transaction { execute_each(connection, statements.drop(settings.size)) }
    end

    # A MySQL dump names the sql_mode only where it differs from the server's default, and escapes backslashes
    # in its strings: under the mode of the session (strict: false, ANSI_QUOTES, NO_BACKSLASH_ESCAPES, ...) the
    # rest would silently mean something else. Other settings an object depends on, such as time_zone, stand in
    # the dump. They are not set here: a dump of an earlier version was written in the time zone of its session.
    #
    # A dump restores the settings of an object after it, which a failed load never reaches: put all of them back.
    #
    # @yieldparam binary [Boolean] Whether the statements have to be sent as bytes, see {#read_statements_as_utf8}
    def with_mysql_session(connection, statements)
      sql_mode = adapter(connection, :mysql).load_sql_mode
      variables = mysql_session_variables(connection, statements)
      saved = variables.map { |name| "@load_#{name} = @@SESSION.#{name}" }
      # Emptied first: mysql2 cannot quote a string under NO_BACKSLASH_ESCAPES
      connection.execute("SET #{saved.join(', ')}, SESSION sql_mode = ''")
      begin
        connection.execute("SET SESSION sql_mode = #{connection.quote(sql_mode)}")
        yield read_statements_as_utf8(connection)
      ensure
        connection.execute("SET #{variables.map { |name| "SESSION #{name} = @load_#{name}" }.join(', ')}")
      end
    end

    # Every setting of an object stands in the dump as "SET @saved_time_zone = @@time_zone, time_zone = ..."
    #
    # @return [Array<String>] Names of the variables to put back. One the server does not know is left out:
    #   the statement that sets it fails, and names its line.
    def mysql_session_variables(connection, statements)
      named = statements.flat_map { |statement| statement.text.start_with?('SET @saved_') ? statement.text.scan(/@saved_(\w+) = @@/).flatten : [] }
      names = (MYSQL_SESSION_VARIABLES | named).map { |name| "'#{name}'" }

      connection.select_rows("SHOW SESSION VARIABLES WHERE Variable_name IN (#{names.join(', ')})").map(&:first).sort
    end

    # A dump is UTF-8. A server that takes it for the encoding of the connection (encoding: latin1 in
    # database.yml) stores other characters, and one that converts its literals to it loses some.
    #
    # @return [Boolean] Whether the server had to be told. The driver still knows the old encoding then
    #   and would convert a UTF-8 string to it; bytes it sends as they are.
    def read_statements_as_utf8(connection)
      character_sets = connection.select_rows('SELECT @@SESSION.character_set_client, @@SESSION.character_set_connection').first
      return false if character_sets.uniq == ['utf8mb4']

      # The server's own default collation, as SET NAMES picks it. character_set_connection = utf8mb4 may pick another one
      connection.execute("SET SESSION character_set_client = utf8mb4, SESSION collation_connection = COLLATION(CONVERT('' USING utf8mb4))")
      true
    end

    # Statements are sent without their trailing ";": MySQL stores whatever follows the body
    # of a single-statement routine or trigger, so it would grow on every dump/load cycle.
    def execute_each(connection, statements, binary: false)
      statements.each do |statement|
        sql = statement.text.delete_suffix(';')
        next create_materialized_view(connection, statement, sql) if sql.start_with?('CREATE MATERIALIZED VIEW')

        connection.execute(binary ? sql.b : sql)
      rescue ActiveRecord::StatementInvalid => e
        raise LoadError, failure_message(statement, e)
      end
    end

    # Creating a materialized view runs its query, which can fail on tables that are still empty: a division
    # by count(*). Such a view is created without its rows, as it is before its first REFRESH.
    def create_materialized_view(connection, statement, sql)
      connection.transaction(requires_new: true) { connection.execute(sql) }
    rescue ActiveRecord::QueryAborted, ActiveRecord::TransactionRollbackError
      raise # a timeout, a deadlock: says nothing about the query
    rescue ActiveRecord::StatementInvalid => e
      connection.execute("#{sql}\nWITH NO DATA")
      Rails.logger&.warn("Materialized view left empty, REFRESH it when its tables have rows. Its query failed: #{failure_message(statement, e)}")
    end

    def failure_message(statement, error)
      path = statement.path.delete_prefix("#{Rails.root}#{File::SEPARATOR}")
      # Drivers may return bytes, which cannot be joined with UTF-8 text
      reason = error.message.dup.force_encoding(Encoding::UTF_8).scrub.strip
      "#{path}:#{statement.line}: #{reason}\nStatement: #{statement.text.lines.first.strip[0, MAX_EXCERPT_LENGTH]}"
    end

    # A dump sets search_path, check_function_bodies, ... for the session that loads it. Rails loads
    # a structure.sql with psql, so the application's own session never changes: put the settings back.
    def restoring_session_settings(connection)
      before = session_settings(connection)
      connection.execute('SET statement_timeout = 0') # meant for web requests, not for building a schema
      yield
    ensure
      changed = before.to_a - session_settings(connection)
      calls = changed.map { |name, value| "set_config(#{connection.quote(name)}, #{connection.quote(value)}, false)" }
      connection.execute("SELECT #{calls.join(', ')}") if calls.any?
    end

    def session_settings(connection)
      connection.select_rows("SELECT name, setting FROM pg_settings WHERE context IN ('user', 'superuser') ORDER BY name")
    end

    # Query log tags are comments: MySQL would store them in routine and trigger bodies
    def without_query_transformers
      transformers = ActiveRecord.query_transformers
      ActiveRecord.query_transformers = []
      yield
    ensure
      ActiveRecord.query_transformers = transformers
    end
  end
end
