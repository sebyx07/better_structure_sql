# frozen_string_literal: true

module BetterStructureSql
  # Loads a schema file or a multi-file schema directory into the database
  #
  # The dump is split into statements, so a failure names the file, the line and
  # the statement. What a failed load leaves behind depends on the database:
  #
  # * PostgreSQL: nothing, up to STATEMENTS_PER_TRANSACTION statements. Longer loads are committed in parts,
  #   and a COMMIT in a hand-written file is obeyed.
  # * SQLite: nothing but the PRAGMAs of the database file (user_version, ...) the dump starts with.
  # * MySQL: everything before the failing statement, because it commits after each DDL statement.
  #
  # Rails loads a structure.sql with the client of the database, in a process of its own, so nothing the file
  # sets reaches the application. This one runs on the application's connection and puts its settings back.
  class SchemaLoader
    # Raised when a schema is missing or one of its statements fails (the cause is ActiveRecord's exception)
    class LoadError < Error; end

    # PostgreSQL locks every object a transaction creates until it ends. A few thousand tables in one
    # transaction exhaust the lock table of a server with default settings ("out of shared memory").
    STATEMENTS_PER_TRANSACTION = 500

    # Whose rights a PostgreSQL session has. pg_settings lists neither
    USER_SETTINGS = %w[session_authorization role].freeze

    # Nor does it list settings of the application: SET app.tenant = ..., SELECT set_config('app.tenant', ...)
    CUSTOM_SETTING = /\A(?:SET\s+(?:SESSION\s+)?|RESET\s+|SELECT\s+(?:pg_catalog\.)?set_config\(\s*')"?(\w+(?:\.\w+)+)/i
    private_constant :USER_SETTINGS, :CUSTOM_SETTING

    # What a load counts on: no timeout, which is meant for web requests; the strings SqlLexer reads; and
    # tables of the kind a dump does not name (it writes USING for the others)
    POSTGRESQL_LOAD_SETTINGS = 'SET statement_timeout = 0; SET standard_conforming_strings = on; SET default_table_access_method = heap'
    private_constant :POSTGRESQL_LOAD_SETTINGS

    # What a dump consists of: a rollback undoes all of it, so it can run twice. Unlike a COMMIT or nextval()
    # in a hand-written file.
    REPEATABLE_STATEMENT = /\A(?:CREATE|ALTER|COMMENT ON|SET|INSERT INTO "schema_migrations")\b/

    # The server reads the strings of a whole batch in one way, so a file that changes it goes one by one
    STRINGS_CHANGED = /\bstandard_conforming_strings\b(?! = on;)/i
    private_constant :REPEATABLE_STATEMENT, :STRINGS_CHANGED

    # SQLite PRAGMAs of the connection. The others are stored in the database file, or answer a question
    CONNECTION_PRAGMAS = %w[
      cache_size foreign_keys ignore_check_constraints legacy_alter_table locking_mode recursive_triggers synchronous
      temp_store trusted_schema writable_schema
    ].freeze
    private_constant :CONNECTION_PRAGMAS

    # What a load sets on a MySQL connection, or SET NAMES does (collation_connection includes character_set_connection)
    MYSQL_SESSION_VARIABLES = %w[sql_mode character_set_client character_set_results collation_connection].freeze

    # The variables a script sets for its session: SET time_zone = ..., SESSION sql_safe_updates = 0. Putting
    # "timestamp" back would stop the clock of the session.
    MYSQL_SET = %r{\A(?:/\*!\d*\s*)?SET\b}i
    MYSQL_ASSIGNMENT = /(?:\bSET|,)\s*(?:(?:SESSION|LOCAL)\s+|@@(?:(?:SESSION|LOCAL)\.)?)?(?!timestamp\b)(\w+)\s*:?=/i
    private_constant :MYSQL_SESSION_VARIABLES, :MYSQL_SET, :MYSQL_ASSIGNMENT

    # Longest part of a failing statement's first line shown in the error
    MAX_EXCERPT_LENGTH = 200

    # Table names shown in the error about a database that is not empty
    MAX_NAMED_TABLES = 5

    IDENTIFIER = /"(?:[^"]|"")+"|`(?:[^`]|``)+`|\[[^\]]+\]|[^\s"`\[\].(;]+/
    CREATE_TABLE = /\ACREATE\s+(?:(?:UNLOGGED|VIRTUAL)\s+)?TABLE\s+IF\s+NOT\s+EXISTS\s+(?<name>#{IDENTIFIER}(?:\s*\.\s*#{IDENTIFIER})?)/i
    private_constant :MAX_NAMED_TABLES, :IDENTIFIER, :CREATE_TABLE

    # The files of a schema directory that a load reads
    SQL_FILES = ['_header.sql', '[0-9]*_*/*.sql'].freeze
    private_constant :SQL_FILES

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

    # The SQL files of a schema directory, in load order
    #
    # @param directory [Pathname, String] Schema directory
    # @return [Array<String>] Paths relative to the directory
    def self.sql_files(directory)
      in_load_order(Dir.glob(SQL_FILES, base: directory).select { |name| File.file?(File.join(directory, name)) })
    end

    # Picks the files that a load reads: the header, then the numbered directories and the
    # files in them, both in byte order of their names
    #
    # @param names [Array<String>] Files of a schema directory, relative to it
    # @return [Array<String>]
    def self.in_load_order(names)
      loaded = names.select { |name| SQL_FILES.any? { |pattern| File.fnmatch?(pattern, name, File::FNM_PATHNAME) } }
      # The header is the only one outside a directory
      loaded.sort_by { |name| name.include?('/') ? name.split('/') : [] }
    end

    # What a load reads from a schema directory, as one text
    #
    # @param files [Hash<String, String>] Contents of the directory's files by their relative paths
    # @return [String] SQL with the same statements
    def self.join(files)
      in_load_order(files.keys).map { |name| terminated(files.fetch(name)) }.join("\n\n")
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
    # @param format [Symbol] :sql or :ruby (defaults to what the name of the file says)
    # @return [void]
    # @raise [LoadError] If there is no schema at the path or a statement fails
    def load(path = nil, format: nil)
      full_path = Rails.root.join(path || config.output_path)
      format ||= full_path.file? && full_path.extname == '.rb' ? :ruby : :sql

      Instrumentation.instrument(:load, path: full_path.to_s) do |event|
        if format == :ruby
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
      statements = read_statements(files, dialect)
      event.update(file_count: files.size, statement_count: statements.size)
      refuse_existing_tables(connection, dialect, statements)
      execute(connection, dialect, statements)
    end

    # A dump says CREATE TABLE IF NOT EXISTS. A table that exists would stay as it is, and the versions of the
    # migrations that change it would be recorded as run. Rails creates its own two tables before some loads.
    def refuse_existing_tables(connection, dialect, statements)
      rails_tables = [ActiveRecord::Base.schema_migrations_table_name, ActiveRecord::Base.internal_metadata_table_name].map { |name| name.split('.').last }
      created = statements.filter_map { |statement| created_table(statement, dialect) }.reject { |_, table| rails_tables.include?(table) }
      existing = existing_tables(connection, dialect, created).map { |names| names.compact.join('.') }
      return if existing.empty?

      raise LoadError, "The database has tables of this schema already: #{existing.first(MAX_NAMED_TABLES).join(', ')}#{' ...' if existing.size > MAX_NAMED_TABLES}. " \
                       'A schema loads into an empty database (rails db:drop db:create db:schema:load). To update this one, run rails db:migrate'
    end

    # @return [Array(String, String), nil] Schema, nil for the current one, and name of the table the statement creates
    def created_table(statement, dialect)
      name = statement.text[CREATE_TABLE, :name]
      return unless name

      schema, table = name.scan(IDENTIFIER).map { |identifier| unquote(identifier, dialect) }
      # "main" is the database file itself
      table && !(dialect == :sqlite && schema.casecmp?('main')) ? [schema, table] : [nil, table || schema]
    end

    def unquote(identifier, dialect)
      quote = identifier[/\A["`\[]/]
      return dialect == :postgresql ? identifier.downcase(:ascii) : identifier unless quote

      identifier[1...-1].gsub(quote * 2, quote)
    end

    # The tables, and views of the same name, that the server would take for the ones to create
    def existing_tables(connection, dialect, tables)
      schemas = dialect == :sqlite ? [] : tables.filter_map(&:first).uniq
      present = connection.data_sources.map { |name| [nil, name] }
      present += connection.select_rows(<<~SQL.squish) if schemas.any?
        SELECT table_schema, table_name FROM information_schema.tables
        WHERE table_schema IN (#{schemas.map { |schema| connection.quote(schema) }.join(', ')})
      SQL
      return tables & present unless ignores_case?(connection, dialect)

      fold = ->(names) { names.map { |name| name&.downcase(:ascii) } }
      present = present.to_set(&fold)
      tables.select { |names| present.include?(fold.call(names)) }
    end

    # Whether "Users" and "users" are one table
    def ignores_case?(connection, dialect)
      dialect == :sqlite || (dialect == :mysql && connection.show_variable('lower_case_table_names').to_i.positive?)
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

    # A sql_mode that one file sets decides what a backslash means in the next ones as well
    def read_statements(files, dialect)
      sql_mode = ''
      files.flat_map do |file|
        lexer = SqlLexer.new(File.read(file), dialect:, sql_mode:)
        statements = lexer.statements.map { |statement| SourceStatement.new(path: file, line: statement.line, text: statement.text) }
        sql_mode = lexer.sql_mode
        cut_off = statements.last if statements.last&.text&.match?(%r{\A/\*(?!M?!)})
        raise LoadError, "#{position(cut_off)}: the file ends within a comment, it may be cut off" if cut_off

        statements
      end
    end

    def execute(connection, dialect, statements)
      without_query_transformers do
        case dialect
        when :postgresql
          with_postgresql_session(connection, statements) do
            one_by_one = statements.any? { |statement| statement.text.match?(STRINGS_CHANGED) }
            statements.each_slice(STATEMENTS_PER_TRANSACTION) { |batch| one_by_one ? execute_in_transaction(connection, batch) : execute_batch(connection, batch) }
          end
        when :sqlite
          with_sqlite_session(connection) { execute_after_pragmas(connection, statements) }
        else
          with_mysql_session(connection, statements) { |binary| execute_each(connection, statements, binary:) }
        end
      end
    end

    # Not config.adapter, which is about the primary database: any other one is loaded here as well
    def adapter(connection, dialect)
      Adapters::Registry.adapter_for(connection, adapter_override: dialect)
    end

    # One transaction: atomic, and one sync to disk instead of one per statement.
    # SQLite ignores or refuses several PRAGMAs and VACUUM (which applies PRAGMA auto_vacuum to a
    # database that has a page already) inside a transaction, so those at the start go before it.
    def execute_after_pragmas(connection, statements)
      settings = statements.take_while { |statement| statement.text.match?(/\A(?:PRAGMA|VACUUM)\b/i) }
      others = statements.drop(settings.size)
      vacuum = settings.find { |statement| statement.text.match?(/\AVACUUM\b/i) }
      raise LoadError, "#{position(vacuum)}: SQLite changes auto_vacuum outside of a transaction only. Load the schema outside of yours" if vacuum && connection.transaction_open?

      execute_each(connection, settings)
      execute_in_transaction(connection, others) if others.any?
    end

    # One round trip per batch, which more than halves the time of a load. PostgreSQL tells the position of some errors
    # only: a failed batch is rolled back, and running it again one by one finds the statement that fails.
    def execute_batch(connection, batch)
      return execute_in_transaction(connection, batch) unless batch.all? { |statement| statement.text.match?(REPEATABLE_STATEMENT) }

      begin
        # The line break ends a comment after a last statement without ";"
        connection.transaction(requires_new: true) { connection.execute(batch.map(&:text).join("\n;\n")) }
      rescue ActiveRecord::ConnectionFailed => e
        raise LoadError, "#{position(batch.first)} to #{position(batch.last)}: #{reason(e)}"
      rescue ActiveRecord::StatementInvalid
        execute_in_transaction(connection, batch)
      end
    end

    # In a transaction of the caller, a failure undoes the load only
    def execute_in_transaction(connection, statements)
      connection.transaction(requires_new: true) { execute_each(connection, statements) }
    rescue ActiveRecord::StatementInvalid => e
      # Not from a statement, which raises LoadError: a deferred constraint is checked when the transaction ends
      raise LoadError, "#{position(statements.first)} to #{position(statements.last)}: the transaction of these statements failed: #{reason(e)}"
    end

    # A dump sets search_path, check_function_bodies, ... for the session that loads it
    def with_postgresql_session(connection, statements)
      adapter(connection, :postgresql).with_utf8_client(connection) do
        custom = statements.filter_map { |statement| statement.text[CUSTOM_SETTING, 1] }.uniq
        before = postgresql_settings(connection, custom)
        connection.execute(POSTGRESQL_LOAD_SETTINGS)
        # A single file sets its path after the extensions, and those are of public. One that sets none means the connection's
        connection.execute('SET search_path TO public') if statements.any? { |statement| statement.text.start_with?('SET search_path') }
        yield
      ensure
        changed = before.to_a - postgresql_settings(connection, custom)
        user = before.to_a.last(USER_SETTINGS.size)
        put_back_postgresql_settings(connection, (changed - user) + user) if changed.any?
      end
    end

    # The user who logged in may set whatever the file could, so the one the caller had comes back last
    def put_back_postgresql_settings(connection, settings)
      calls = settings.map { |name, value| "set_config(#{connection.quote(name)}, #{connection.quote(value)}, false)" }
      connection.execute("SET SESSION AUTHORIZATION DEFAULT; SELECT #{calls.join(', ')}")
    end

    # @return [Array<Array(String, String)>] Names and values, nil for a setting that does not exist; {USER_SETTINGS} last
    def postgresql_settings(connection, custom)
      listed = connection.select_rows("SELECT name, setting FROM pg_settings WHERE context IN ('user', 'superuser') ORDER BY name")
      listed + (custom + USER_SETTINGS).map { |name| [name, connection.select_value("SELECT current_setting(#{connection.quote(name)}, true)")] }
    end

    def with_sqlite_session(connection)
      before = connection_pragmas(connection)
      yield
    ensure
      (before.to_a - connection_pragmas(connection)).each { |name, value| connection.execute("PRAGMA #{name} = #{value}") }
    end

    def connection_pragmas(connection)
      CONNECTION_PRAGMAS.map { |name| [name, connection.select_value("PRAGMA #{name}")] }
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
      before = mysql_session_variables(connection, statements)
      saved = before.map { |name, _| "@load_#{name} = @@SESSION.#{name}" }
      # Emptied first: mysql2 cannot quote a string under NO_BACKSLASH_ESCAPES
      connection.execute("SET #{saved.join(', ')}, SESSION sql_mode = ''")
      begin
        connection.execute("SET SESSION sql_mode = #{connection.quote(sql_mode)}")
        yield read_statements_as_utf8(connection)
      ensure
        changed = before - mysql_session_variables(connection, statements)
        connection.execute("SET #{changed.map { |name, _| "SESSION #{name} = @load_#{name}" }.join(', ')}") if changed.any?
      end
    end

    # @return [Array<Array(String, String)>] Names and values of the variables a load can change. One the server
    #   does not know is left out: the statement that sets it fails, and names its line.
    def mysql_session_variables(connection, statements)
      set = statements.filter_map { |statement| statement.text if statement.text.match?(MYSQL_SET) }
      names = MYSQL_SESSION_VARIABLES | set.flat_map { |sql| sql.scan(MYSQL_ASSIGNMENT).flatten }

      connection.select_rows("SHOW SESSION VARIABLES WHERE Variable_name IN (#{names.map { |name| "'#{name}'" }.join(', ')})").sort
    end

    # A dump is UTF-8. A server that takes it for the encoding of the connection (encoding: latin1 in
    # database.yml) stores other characters, and one that converts its literals to it loses some.
    #
    # Stored code keeps the collation of the connection. A dump names it where it is not the server's
    # own default, which is what SET NAMES picks; character_set_connection = utf8mb4 may pick another one.
    #
    # @return [Boolean] Whether the driver knows another encoding, and would convert a UTF-8 string to it.
    #   Bytes it sends as they are.
    def read_statements_as_utf8(connection)
      character_sets = connection.select_rows('SELECT @@SESSION.character_set_client, @@SESSION.character_set_connection').first
      connection.execute("SET SESSION character_set_client = utf8mb4, SESSION collation_connection = COLLATION(CONVERT('' USING utf8mb4))")
      character_sets.uniq != ['utf8mb4']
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
      "#{position(statement)}: #{reason(error)}\nStatement: #{statement.text.lines.first.strip[0, MAX_EXCERPT_LENGTH]}"
    end

    def position(statement)
      "#{statement.path.delete_prefix("#{Rails.root}#{File::SEPARATOR}")}:#{statement.line}"
    end

    # Drivers may return bytes, which cannot be joined with UTF-8 text
    def reason(error)
      error.message.dup.force_encoding(Encoding::UTF_8).scrub.strip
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
