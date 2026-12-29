# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'securerandom'
require 'tmpdir'
require_relative 'schema_merge/markers'

module BetterStructureSql
  # Stores, finds and restores versions of the dumped schema
  #
  # Versions live in one place, the database SchemaVersion connects to: the primary
  # one, unless the application connects the model to another.
  module SchemaVersions
    # What a dump for another database begins with, below its comments. None of it runs on the one it is listed for
    FOREIGN_START = {
      postgresql: /PRAGMA\b|SET\s+(?:@|collation_connection\b|foreign_key_checks\b)|CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?`/i,
      mysql: /PRAGMA\b|SET\s+client_encoding\b/i,
      sqlite: /SET\b/i
    }.transform_values { |start| /\A(?:\s|--[^\n]*\n)*(#{start}[^\n]*)/ }.freeze

    # Where a restore tries a version out in a temporary database, and what reaches out of that one: to the whole
    # server, or to another database. The extension pg_cron can only be in the one that the settings of the server name,
    # and a version that asks for the name of its database expects another one. MySQL is not here: any statement can
    # name another database there, and the events of a temporary one run at once
    REACHES_OUT = {
      postgresql: /\b(?:(?:CREATE|ALTER|DROP)\s+(?:ROLE|USER|GROUP|DATABASE|TABLESPACE|SUBSCRIPTION|SERVER)|ALTER\s+SYSTEM
                   |ON\s+(?:DATABASE|ROLE|TABLESPACE)|(?:REASSIGN|DROP)\s+OWNED|dblink\w*(?=\s*\()|pg_cron|current_(?:database|catalog))\b/ix,
      sqlite: /\b(?:ATTACH|VACUUM\b[^;]*\bINTO)\b/i
    }.freeze

    # A server that lets an account into some databases only. Any other failure to connect may be over in a moment
    KEPT_OUT = /pg_hba|password|authentication/i
    private_constant :FOREIGN_START, :REACHES_OUT, :KEPT_OUT

    class << self
      # Stores the schema on disk, unless it equals the latest stored version
      #
      # Safe to run on several servers at once: they store one version, not one each. Only the very
      # first version can be stored twice that way, on MySQL and MariaDB. In a transaction of the caller the
      # others wait until that has ended; MariaDB refuses one that has read versions another process changed since.
      # The schema file or directory on disk is never modified.
      #
      # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database the schema was
      #   dumped from. Only its server version is read: this does not choose where the version is stored.
      # @param config [Configuration] Configuration naming the schema output path and the retention limit
      # @return [StoreResult] Result indicating stored or skipped
      # @raise [SchemaVersionError] If there is no schema to store or no table to store it in, if a restore would
      #   refuse the version, or if the caller's transaction cannot see what others stored since it began
      def store_current(connection = BetterStructureSql.connection, config: BetterStructureSql.configuration)
        Instrumentation.instrument(:store, output_path: config.output_path) do |event|
          store_if_changed(connection, config).tap do |result|
            event.merge!(stored: result.stored?, version_id: result.version_id, content_hash: result.hash)
          end
        end
      end

      # Stores a schema version with explicit parameters: no deduplication, no cleanup
      #
      # It becomes the latest version, unless created_at is given to file an older one.
      #
      # @param content [String] Schema content
      # @param content_hash [String] MD5 hash of content
      # @param format_type [String] Format type ('sql' or 'rb')
      # @param pg_version [String] Version of the database server, whichever database it is
      # @param attributes [Hash] Other columns: output_mode ('single_file' or 'multi_file'), and for
      #   'multi_file' zip_archive (ZIP of the directory) and file_count (number of SQL files); created_at
      # @return [SchemaVersion] Created version
      # @raise [SchemaVersionError] If there is no table, or the schema is larger than its column
      def store(content:, content_hash:, format_type:, pg_version:, **attributes)
        ensure_table_exists!
        ensure_columns_hold!('content' => content, 'zip_archive' => attributes[:zip_archive])

        SchemaVersion.create!(
          content:, content_hash:, format_type:, pg_version:, output_mode: 'single_file',
          created_at: created_after(SchemaVersion.maximum(:created_at)), **attributes
        )
      end

      # Replaces the schema of a database with a stored version
      #
      # The database is purged (every table and all data are dropped, the stored schema versions included), so the
      # stored schema loads into an empty database. A version that cannot be loaded is refused before that. PostgreSQL
      # and SQLite load it into a temporary database first, or a line on stderr says why not. On MySQL and MariaDB some
      # mistakes only the server finds, after the purge.
      # The application stays connected to the database it was connected to, whichever one is replaced.
      #
      # @param version [SchemaVersion] Version to restore, already read from the database
      # @param db_config [ActiveRecord::DatabaseConfigurations::DatabaseConfig] Database to replace
      # @return [void]
      # @raise [SchemaVersionError] If the version cannot be restored, if a transaction is open, which would be
      #   lost, or if the server would not create the database again; the database is unchanged
      # @raise [SchemaLoader::LoadError] If a statement fails after all. The message of this error, and of any other one
      #   after the purge, says that the database was dropped, where the version is kept and how to load a schema.
      #   When no error ends the load (Ctrl-C, SIGTERM, an exit in a schema.rb), stderr says it
      def restore(version, db_config: ActiveRecord::Base.connection_db_config)
        raise SchemaVersionError, 'A restore reconnects, which would roll back the open transaction' if BetterStructureSql.connection.transaction_open?

        application_db_config = ActiveRecord::Base.connection_db_config
        dialect = dialect_of(db_config.adapter)
        raise SchemaVersionError, 'Rails cannot purge a SQLite database that is given as a URI. The database was not changed' if dialect == :sqlite && db_config.database.to_s.start_with?('file:')

        Dir.mktmpdir('schema_restore') do |directory|
          path = extraction_path(version, directory)
          obstacle = obstacle_to_load(version, path, dialect)
          raise SchemaVersionError, refused_version_message(version, obstacle) if obstacle

          refuse_failing_create(db_config, dialect)
          # A database in memory would be gone with its connection
          rehearse(version, path, db_config, dialect) if REACHES_OUT.key?(dialect) && db_config.database != ':memory:'
          replace_schema(version, path, db_config)
        ensure
          # Also when purge fails: it connects to a maintenance database
          ActiveRecord::Base.establish_connection(application_db_config)
        end
      end

      # @return [SchemaVersion, nil] The version stored last
      def latest
        SchemaVersion.latest if table_exists?
      end

      # @return [Array<SchemaVersion>] All versions, newest first
      def all_versions
        table_exists? ? SchemaVersion.latest_first.to_a : []
      end

      # @param id [Integer] Version ID
      # @return [SchemaVersion, nil] Found version or nil
      def find(id)
        SchemaVersion.find_by(id:) if table_exists?
      end

      # @return [Integer] Number of stored versions
      def count
        table_exists? ? SchemaVersion.count : 0
      end

      # @param format_type [String] Format type ('sql' or 'rb')
      # @return [Array<SchemaVersion>] Matching versions, newest first
      def by_format(format_type)
        table_exists? ? SchemaVersion.by_format(format_type).latest_first.to_a : []
      end

      # @param content [String] Schema content to hash
      # @return [String] 32-character MD5 hexdigest
      # @raise [ArgumentError] If content is nil
      def calculate_hash(content)
        raise ArgumentError, 'Content cannot be nil' if content.nil?

        Digest::MD5.hexdigest(content)
      end

      # @return [String, nil] Hash of the latest version or nil if no versions exist
      def latest_hash
        SchemaVersion.latest_first.pick(:content_hash) if table_exists?
      end

      # @param hash [String] Content hash to search for
      # @return [Boolean] Whether a stored version has it
      def hash_exists?(hash)
        table_exists? && SchemaVersion.exists?(content_hash: hash)
      end

      # @param hash [String] Content hash to search for
      # @return [SchemaVersion, nil] The newest version with that hash, or nil
      def find_by_hash(hash)
        SchemaVersion.latest_first.find_by(content_hash: hash) if table_exists?
      end

      # Deletes the versions beyond the retention limit, oldest first
      #
      # @param config [Configuration] Configuration naming the retention limit (0 keeps every version)
      # @return [Integer] Number of versions deleted
      def cleanup!(config: BetterStructureSql.configuration)
        table_exists? ? delete_excess(SchemaVersion.all, config.schema_versions_limit) : 0
      end

      # @return [Boolean] Whether there is a table to read versions from
      # @raise [SchemaVersionError] If version 0.1.0 of the gem created it, without the column for the hash
      def table_exists?
        return false unless BetterStructureSql.connection(SchemaVersion).table_exists?(SchemaVersion.table_name)
        return true if SchemaVersion.column_names.include?('content_hash')

        SchemaVersion.reset_column_information # A migration of this process may add it
        raise SchemaVersionError, missing_hash_message
      rescue ActiveRecord::NoDatabaseError
        false
      end

      private

      def store_if_changed(connection, config)
        pg_version = DatabaseVersion.detect(connection)
        dialect = dialect_of(connection.adapter_name)

        one_at_a_time do |versions|
          # Not before it is this one's turn: another process may have dumped and stored a newer schema meanwhile
          schema, files = read_schema(config)
          latest = versions.latest_first.select(:id, :content_hash, :format_type, :output_mode, :created_at).first
          unchanged = latest && same_schema?(latest, schema) && obstacle_to_restore(versions.find(latest.id), dialect).nil?
          next StoreResult.new(skipped: true, version_id: latest.id, hash: latest.content_hash, total_count: versions.count) if unchanged

          version = store(pg_version:, created_at: created_after(latest&.created_at), **schema, **archive_of(files))
          refuse_unrestorable(versions.find(version.id), dialect)
          delete_excess(versions, config.schema_versions_limit)
          StoreResult.new(skipped: false, version:, total_count: versions.count)
        end
      end

      # @return [Array(Hash, Hash)] What is stored of the schema on disk, and the files of a directory
      def read_schema(config)
        path = Rails.root.join(config.output_path)
        # Read once: a dump at this moment must not leave a version whose text and archive are two schemas
        files = FileWriter.new.read_directory(path) if path.directory?
        content = files ? SchemaLoader.join(files) : (path.read if path.exist?)
        raise SchemaVersionError, missing_schema_message(config.output_path) if content.blank?

        format_type = !files && path.extname == '.rb' ? 'rb' : 'sql'
        [{ content:, content_hash: calculate_hash(content), format_type:, output_mode: files ? 'multi_file' : 'single_file' }, files]
      end

      # The text of a directory can equal that of a file, which has no archive
      def same_schema?(version, schema)
        %i[content_hash format_type output_mode].all? { |name| version[name] == schema[name] }
      end

      # Before the cleanup deletes what could be restored. The version is the one read back: the database may have cut it
      def refuse_unrestorable(version, dialect)
        obstacle = obstacle_to_restore(version, dialect)
        raise SchemaVersionError, "The schema was not stored, because it could not be restored: #{obstacle}" if obstacle
      end

      # @return [String, nil] What a restore on this server would refuse the version for, nil if nothing
      def obstacle_to_restore(version, dialect)
        Dir.mktmpdir('schema_version') { |directory| obstacle_to_load(version, extraction_path(version, directory), dialect) }
      end

      # Ranked from the newest: whatever another process stores or deletes meanwhile, a version
      # found beyond the limit stays beyond it. Two statements: MySQL has no LIMIT in a subquery.
      def delete_excess(versions, limit)
        limit.positive? ? SchemaVersion.where(id: versions.latest_first.offset(limit).ids).delete_all : 0
      end

      # Runs a block while no other process stores a version: they wait until its transaction has ended, or the
      # one of the caller that it is part of
      #
      # @yieldparam versions [ActiveRecord::Relation<SchemaVersion>] The versions stored so far
      def one_at_a_time(&)
        # A job or a request may have cached what was stored before
        SchemaVersion.uncached do
          case BetterStructureSql.connection(SchemaVersion).adapter_name
          when /postg/i then one_at_a_time_on_postgresql(&)
          when /sqlite/i then one_at_a_time_on_sqlite(&)
          else one_at_a_time_on_mysql(&)
          end
        end
      end

      def one_at_a_time_on_postgresql
        ensure_table_exists!
        connection = BetterStructureSql.connection(SchemaVersion)
        isolation = connection.select_value('SHOW transaction_isolation') if connection.transaction_open?
        if isolation&.match?(/repeatable|serializable/)
          raise SchemaVersionError, "A #{isolation} transaction does not see the versions that others stored since it began. " \
                                    'Store the schema outside of it'
        end

        SchemaVersion.transaction(requires_new: true) do
          # Reading the versions goes on
          connection.execute("LOCK TABLE #{SchemaVersion.quoted_table_name} IN SHARE ROW EXCLUSIVE MODE")
          yield SchemaVersion.all
        end
      end

      def one_at_a_time_on_sqlite
        SchemaVersion.transaction(requires_new: true) do
          take_write_lock_of_sqlite
          ensure_table_exists!
          yield SchemaVersion.all
        end
      end

      # The first statement: a transaction that has read anything, even whether the table exists, fails if it has to
      # wait for the lock. It changes nothing
      def take_write_lock_of_sqlite
        BetterStructureSql.connection(SchemaVersion).execute("UPDATE #{SchemaVersion.quoted_table_name} SET id = id WHERE 1 = 0")
      rescue ActiveRecord::StatementInvalid
        ensure_table_exists!
        raise
      end

      # Everything is read with locks. Other reads see what was there when the transaction began, and MariaDB
      # refuses to lock what changed since. LOCK TABLES would commit the transaction of the caller.
      def one_at_a_time_on_mysql
        ensure_table_exists!
        # Without a version there is nothing to lock: two processes that try, and then store, end in a deadlock
        versions = SchemaVersion.lock.order(:id).pick(:id) ? SchemaVersion.lock : SchemaVersion.all

        SchemaVersion.transaction(requires_new: true) do
          # The oldest version, not the latest: locking that one locks the end of the table with it, where the
          # process that is storing inserts
          versions.order(:id).pick(:id)
          yield versions
        end
      end

      def missing_schema_message(output_path)
        "No schema found at #{output_path}. Dump it first with: rails db:schema:dump_better"
      end

      # Named after what the database is, as {SchemaLoader} does
      #
      # @param adapter_name [String] Of a connection or a configuration
      # @return [Symbol] :postgresql, :mysql or :sqlite
      def dialect_of(adapter_name)
        case adapter_name
        when /sqlite/i then :sqlite
        when /mysql|trilogy/i then :mysql
        else :postgresql
        end
      end

      # The file or the directory that a restore loads
      def extraction_path(version, directory)
        File.join(directory, version.multi_file? ? 'schema' : "schema.#{version.format_type}")
      end

      # Writes a version to where a restore loads it from, and looks for all that would stop the load and does not
      # take a server to find
      #
      # @return [String, nil] nil if nothing does
      def obstacle_to_load(version, path, dialect)
        damage_of(version, dialect) || extraction_damage_of(version, path, dialect) || misreading_of(version, path, dialect)
      end

      # What keeps a version from being restored as it was stored
      #
      # @return [String, nil] nil if nothing does
      def damage_of(version, dialect)
        return 'its content does not match its hash' unless version.intact?
        return unless version.multi_file?
        return 'it has no ZIP archive' unless version.zip_archive?
        return if text_of?(ZipGenerator.read(version.zip_archive), version, dialect)

        'its ZIP archive does not hold the files of its text, or one of them has no ";" after its last statement'
      rescue ZipGenerator::ZipError => e
        e.message
      end

      # Whether a load of the files executes the text of a version
      #
      # Up to 0.3.1 the text was the files as they are, joined by an empty line, which does not tell where a file
      # ended. Two views without a ";" and a comment between them give the same text wherever the archive divides
      # them, and a load of the wrong half fails after the purge. So no file may leave its last statement open:
      # then each boundary is one between two statements, and any division of them loads the same.
      def text_of?(files, version, dialect)
        text = version.content.b
        return true if SchemaLoader.join(files).b == text

        loaded = files.values_at(*SchemaLoader.in_load_order(files.keys))
        loaded.all? { |sql| ends_last_statement?(sql, dialect) } && loaded.join("\n\n").b == text
      end

      def ends_last_statement?(sql, dialect)
        last_statement = SqlLexer.new(sql, dialect:).statements.last
        last_statement.nil? || last_statement.text.end_with?(';')
      end

      # Writes what a restore loads, the file or the directory a multi-file version was stored from, and reads it back
      #
      # @return [String, nil] What went wrong
      def extraction_damage_of(version, path, dialect)
        return File.binwrite(path, version.content) && nil unless version.multi_file?

        version.extract_zip_to_directory(path)
        return if text_of?(FileWriter.new.read_directory(path), version, dialect)

        'its files overwrite each other on this file system, which may not tell upper from lower case'
      end

      # Why a load would stop at the text before it runs a statement, or fail in any case
      #
      # @return [String, nil] nil if it would not
      def misreading_of(version, path, dialect)
        return ruby_error_in(version, path) if version.format_type == 'rb'
        return 'it has the markers of a merge conflict, <<<<<<< and >>>>>>>' if SchemaMerge::Markers.left_in?(version.content, dialect:)

        foreign = version.content[FOREIGN_START.fetch(dialect), 1]
        return "it is a dump of another database, which begins with #{foreign}" if foreign

        'it has no statement, so nothing would be loaded' if SchemaLoader.check(path, dialect:).zero?
      rescue SchemaLoader::LoadError => e
        e.message.gsub("#{version.multi_file? ? path : File.dirname(path)}/", '')
      end

      def ruby_error_in(version, path)
        RubyVM::InstructionSequence.compile(version.content, File.basename(path))
        nil
      rescue SyntaxError => e
        e.message
      end

      # Rails purges the database of a server by dropping and creating it. The server may do the first and refuse the
      # second: the privilege, the encoding, the template. It looks at these before it looks whether there is a
      # database of that name, so the attempt to create the one that is there changes nothing, and tells.
      def refuse_failing_create(db_config, dialect)
        case dialect
        when :postgresql then ActiveRecord::Tasks::PostgreSQLDatabaseTasks.new(db_config).create
        when :mysql then ActiveRecord::Tasks::MySQLDatabaseTasks.new(db_config).create
        end
      rescue ActiveRecord::DatabaseAlreadyExists
        nil # There is nothing else against it
      rescue ActiveRecord::StatementInvalid => e
        raise SchemaVersionError, "A restore drops the database and creates it again, which the server refuses: #{e.message.strip}. " \
                                  'The database was not changed'
      end

      # Loads the version into a temporary database, so that what only the server finds is found while nothing is lost
      def rehearse(version, path, db_config, dialect)
        itself = /(?<![\w$])"?#{Regexp.escape(db_config.database.to_s)}"?\s*\.\s*[^.\s]+\s*\.\s*[^\s(),;']+/i # shop.public.orders
        reach = version.content[REACHES_OUT.fetch(dialect)] || version.content[itself]
        return say_untried(version, "it has #{reach.squish}, which reaches out of its database") if reach

        temporary = temporary_config(db_config, dialect, File.dirname(path))
        uninterrupted { refuse_failing_create(temporary, dialect) }
        ActiveRecord::Base.establish_connection(temporary)
        ActiveRecord::Base.connection.select_value('SELECT 1')
        load_temporary(version, path)
      # Created, but a pg_hba.conf or a pooler lists the databases by name, or wants another password for this one
      rescue ActiveRecord::NoDatabaseError, ActiveRecord::ConnectionNotEstablished => e
        reason = (e.cause || e).message.strip
        raise SchemaVersionError, untried_message(version, "#{reason}\nThe database was not changed") unless e.is_a?(ActiveRecord::NoDatabaseError) || reason.match?(KEPT_OUT)

        say_untried(version, reason)
      ensure
        uninterrupted { drop_temporary(temporary) } if temporary && dialect == :postgresql
      end

      # A schema.rb can raise anything, and end the process
      def load_temporary(version, path)
        SchemaLoader.new(rehearsal: true).load_and_record(path)
      rescue StandardError, ScriptError, SystemExit => e
        raise if interrupted?(e)

        line = e.backtrace.to_a.find { |place| place.start_with?("#{path}:") }.to_s[/\A.*?:\d+/] unless e.message.include?(path)
        raise SchemaVersionError, refused_version_message(version, [line, e.message].compact.join(': ').gsub("#{File.dirname(path)}/", ''))
      end

      # ActiveRecord may fail to roll back after an interrupt, and raises that error instead
      def interrupted?(error)
        error.is_a?(SignalException) || (error.cause && interrupted?(error.cause))
      end

      # The same settings (template, encoding, ...) with a name that nobody has, which PostgreSQL would cut after 63 bytes
      def temporary_config(db_config, dialect, directory)
        database = dialect == :sqlite ? "#{directory}/rehearsal.sqlite3" : "#{db_config.database.to_s.byteslice(0, 38).scrub('')}_restore_#{SecureRandom.hex(8)}"
        ActiveRecord::DatabaseConfigurations::HashConfig.new(db_config.env_name, db_config.name, db_config.configuration_hash.merge(database:))
      end

      def drop_temporary(temporary)
        ActiveRecord::Base.establish_connection(temporary.configuration_hash.merge(database: 'postgres', schema_search_path: 'public'))
        connection = ActiveRecord::Base.connection
        # A session whose statement was interrupted may still be there
        connection.execute("DROP DATABASE IF EXISTS #{connection.quote_table_name(temporary.database)} WITH (FORCE)")
      end

      # Runs a block to its end before Ctrl-C, SIGTERM or a closed terminal do what they do. The server goes on with a
      # CREATE or a DROP DATABASE whose client is gone, and nobody would drop the temporary one
      def uninterrupted
        received = []
        handlers = (%w[HUP INT QUIT TERM] & Signal.list.keys).index_with { |signal| trap(signal) { received << signal } }
        yield
      ensure
        handlers&.each { |signal, handler| trap(signal, handler || 'DEFAULT') }
        Process.kill(received.first, Process.pid) if received.any?
      end

      # The database may hold the only copy of the version. So it is in a file before the purge, which stays unless the
      # load ends well: a server can go on with a purge after the error, and drop a database that is still there
      def replace_schema(version, path, db_config)
        kept = File.join(Dir.mktmpdir("schema_version_#{version.id}_"), File.basename(path))
        FileUtils.mv(path, kept)
        fate = :unknown
        ActiveRecord::Tasks::DatabaseTasks.purge(db_config)
        fate = :dropped
        ActiveRecord::Base.establish_connection(db_config)
        SchemaLoader.new.load_and_record(kept)
        fate = nil
        FileUtils.rm_rf(File.dirname(kept))
      rescue StandardError, ScriptError => e # A Ruby schema can raise anything
        raise unless fate

        fate = :dropped if fate == :unknown && gone?(db_config)
        message = lost_database_message(version, db_config, kept, fate)
        fate = nil
        raise e, "#{e.message}\n#{message}"
      ensure
        say lost_database_message(version, db_config, kept, fate) if fate # Ctrl-C, SIGTERM, an exit in a schema.rb
      end

      def gone?(db_config)
        ActiveRecord::Tasks::DatabaseTasks.with_temporary_connection(db_config) { |connection| connection.select_value('SELECT 1') }
        false
      rescue ActiveRecord::NoDatabaseError
        true
      rescue ActiveRecord::ActiveRecordError
        false # Nobody knows: the server does not answer
      end

      def say_untried(version, reason) = say(untried_message(version, reason))

      def untried_message(version, reason)
        "Schema version #{version.id} could not be tried out in a temporary database first: #{reason}"
      end

      def say(message)
        Rails.logger&.warn(message) # The terminal may be gone
        $stderr.puts message # rubocop:disable Style/StderrPuts -- warn is silent under ruby -W0
      end

      def refused_version_message(version, obstacle)
        # The one of a server ends with the statement, on a line of its own
        "Schema version #{version.id} cannot be restored: #{obstacle}#{obstacle.include?("\n") ? "\n" : '. '}The database was not changed. Restore another version, or save " \
          "the text of this one with File.write('schema.#{version.format_type}', BetterStructureSql::SchemaVersion.find(#{version.id}).content), " \
          'correct it, and load it into an empty database'
      end

      def lost_database_message(version, db_config, kept, fate)
        known = if fate == :dropped then 'was dropped before that, with everything in it. To'
                else 'may still be there. After a timeout or a lost connection a server can drop it later. If it is gone or empty,'
                end
        "Database #{db_config.database} #{known} load the schema of the application: " \
          "#{SchemaLoader.rails_command(db_config, 'db:drop', 'db:create', 'db:schema:load')}. Version #{version.id} is kept in #{kept}: " \
          "BetterStructureSql::SchemaLoader.new.load_and_record('#{kept}') loads it into an empty database"
      end

      # Versions are ranked by time everywhere. A server whose clock is behind must not file its version below
      # the latest one: the cleanup could delete it, and the next schema would be compared with the wrong version.
      def created_after(latest_time)
        [Time.current, latest_time].compact.max
      end

      # MySQL gives a text or binary column without a limit 64 KB. Without strict mode it cuts
      # a longer value and reports success, so the size is compared here.
      #
      # @param values [Hash<String, String>] Column name => value
      def ensure_columns_hold!(values)
        connection = BetterStructureSql.connection(SchemaVersion)
        return unless connection.adapter_name.match?(/mysql|trilogy/i)

        connection.columns(SchemaVersion.table_name).each do |column|
          size = values[column.name].to_s.bytesize
          raise SchemaVersionError, column_too_small_message(column, size) if column.limit && size > column.limit
        end
      end

      def column_too_small_message(column, size)
        table = SchemaVersion.table_name
        "The schema does not fit into table #{table}: #{column.name} needs #{size} bytes and holds #{column.limit}. " \
          "Widen the columns in a migration:\n  " \
          "change_column :#{table}, :content, :text, limit: 16.megabytes, null: false\n  " \
          "change_column :#{table}, :zip_archive, :binary, limit: 16.megabytes"
      end

      # @param files [Hash, nil] Contents of the files, if the schema is a directory
      def archive_of(files)
        files ? { zip_archive: ZipGenerator.create_from_file_map(files), file_count: SchemaLoader.in_load_order(files.keys).size } : {}
      end

      def ensure_table_exists!
        return if table_exists?

        raise SchemaVersionError, "Schema versions table does not exist. Run migration first:\n  " \
                                  "rails generate better_structure_sql:migration\n  " \
                                  'rails db:migrate'
      end

      # The hashes too: a version without one counts as damaged
      def missing_hash_message
        table = SchemaVersion.table_name
        "Table #{table} has no column content_hash: version 0.1.0 of this gem created it. Add the column in a migration:\n  " \
          "add_column :#{table}, :content_hash, :string, limit: 32\n  " \
          "BetterStructureSql::SchemaVersion.reset_column_information\n  " \
          "BetterStructureSql::SchemaVersion.find_each { |version| version.update!(content_hash: Digest::MD5.hexdigest(version.content)) }\n  " \
          "change_column_null :#{table}, :content_hash, false\n  " \
          "add_index :#{table}, :content_hash"
      end
    end
  end
end
