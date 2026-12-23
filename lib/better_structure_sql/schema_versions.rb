# frozen_string_literal: true

require 'digest'
require 'tmpdir'

module BetterStructureSql
  # Stores, finds and restores versions of the dumped schema
  #
  # Versions live in one place, the database SchemaVersion connects to: the primary
  # one, unless the application connects the model to another.
  module SchemaVersions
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
      # The database is purged first (every table and all data are dropped, the stored
      # schema versions included), so the stored schema loads into an empty database.
      # A damaged version is refused before that, and a multi-file version without its
      # archive. SQL that fails to load leaves the database without the schema it had.
      # The application stays connected to the database it was connected to, whichever
      # one is replaced.
      #
      # @param version [SchemaVersion] Version to restore, already read from the database
      # @param db_config [ActiveRecord::DatabaseConfigurations::DatabaseConfig] Database to replace
      # @return [void]
      # @raise [SchemaVersionError] If the content does not match its hash, or the ZIP archive does not hold
      #   the files of the content, if a transaction is open, which would be lost, or if the role may not create
      #   databases, which PostgreSQL needs for the purge; the database is unchanged
      # @raise [SchemaLoader::LoadError] If a statement fails
      def restore(version, db_config: ActiveRecord::Base.connection_db_config)
        raise SchemaVersionError, 'A restore reconnects, which would roll back the open transaction' if BetterStructureSql.connection.transaction_open?

        application_db_config = ActiveRecord::Base.connection_db_config
        Dir.mktmpdir('schema_restore') do |directory|
          path = File.join(directory, version.multi_file? ? 'schema' : "schema.#{version.format_type}")
          damage = damage_of(version) || extraction_damage_of(version, path)
          raise SchemaVersionError, damaged_version_message(version, damage) if damage

          refuse_drop_without_create(db_config)
          ActiveRecord::Tasks::DatabaseTasks.purge(db_config)
          ActiveRecord::Base.establish_connection(db_config)
          SchemaLoader.new.load_and_record(path)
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

      private

      def store_if_changed(connection, config)
        pg_version = DatabaseVersion.detect(connection)

        one_at_a_time do |versions|
          # Not before it is this one's turn: another process may have dumped and stored a newer schema meanwhile
          schema, files = read_schema(config)
          latest = versions.latest_first.select(:id, :content_hash, :format_type, :output_mode, :created_at).first
          unchanged = latest && same_schema?(latest, schema) && obstacle_to_restore(versions.find(latest.id)).nil?
          next StoreResult.new(skipped: true, version_id: latest.id, hash: latest.content_hash, total_count: versions.count) if unchanged

          version = store(pg_version:, created_at: created_after(latest&.created_at), **schema, **archive_of(files))
          refuse_unrestorable(versions.find(version.id))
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
      def refuse_unrestorable(version)
        obstacle = obstacle_to_restore(version)
        raise SchemaVersionError, "The schema was not stored, because it could not be restored: #{obstacle}" if obstacle
      end

      # What a restore on this server would refuse the version for
      #
      # @return [String, nil] nil if nothing
      def obstacle_to_restore(version)
        damage_of(version) || Dir.mktmpdir('schema_version') { |directory| extraction_damage_of(version, File.join(directory, 'schema')) }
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

      # What keeps a version from being restored as it was stored
      #
      # @return [String, nil] nil if nothing does
      def damage_of(version)
        return 'its content does not match its hash' unless version.intact?
        return unless version.multi_file?
        return 'it has no ZIP archive' unless version.zip_archive?

        'its ZIP archive does not hold the files of its text, or one of them has no ";" after its last statement' unless text_of?(ZipGenerator.read(version.zip_archive), version)
      rescue ZipGenerator::ZipError => e
        e.message
      end

      # Whether a load of the files executes the text of a version
      #
      # Up to 0.3.1 the text was the files as they are, joined by an empty line, which does not tell where a file
      # ended. Two views without a ";" and a comment between them give the same text wherever the archive divides
      # them, and a load of the wrong half fails after the purge. So no file may leave its last statement open:
      # then each boundary is one between two statements, and any division of them loads the same.
      def text_of?(files, version)
        text = version.content.b
        return true if SchemaLoader.join(files).b == text

        loaded = files.values_at(*SchemaLoader.in_load_order(files.keys))
        loaded.all? { |sql| ends_last_statement?(sql) } && loaded.join("\n\n").b == text
      end

      def ends_last_statement?(sql)
        connection = BetterStructureSql.connection(SchemaVersion)
        dialect = Adapters::Registry.adapter_for(connection, adapter_override: BetterStructureSql.configuration.adapter).dialect
        last_statement = SqlLexer.new(sql, dialect:).statements.last
        last_statement.nil? || last_statement.text.end_with?(';')
      end

      # Writes what a restore loads, the file or the directory a multi-file version was stored from, and reads it back
      #
      # @return [String, nil] What went wrong
      def extraction_damage_of(version, path)
        return File.binwrite(path, version.content) && nil unless version.multi_file?

        version.extract_zip_to_directory(path)
        return if text_of?(FileWriter.new.read_directory(path), version)

        'its files overwrite each other on this file system, which may not tell upper from lower case'
      end

      # Rails purges a PostgreSQL database by dropping and creating it. Its owner may drop it without being allowed
      # to create one
      def refuse_drop_without_create(db_config)
        return unless db_config.adapter.match?(/postg/i)

        maintenance = db_config.configuration_hash.merge(database: 'postgres', schema_search_path: 'public')
        server = ActiveRecord::DatabaseConfigurations::HashConfig.new(db_config.env_name, db_config.name, maintenance)
        role = 'SELECT rolcreatedb OR rolsuper FROM pg_roles WHERE rolname = current_user'
        return if ActiveRecord::Tasks::DatabaseTasks.with_temporary_connection(server) { |connection| connection.select_value(role) }

        raise SchemaVersionError, 'A restore drops the database and creates it again, which this role may not do: it needs CREATEDB. ' \
                                  'The database was not changed'
      end

      def damaged_version_message(version, damage)
        message = "Schema version #{version.id} is damaged: #{damage}. The database was not changed"
        return message unless version.multi_file?

        "#{message}. To use its text all the same, save it with File.write('structure.sql', " \
          "BetterStructureSql::SchemaVersion.find(#{version.id}).content), add the missing \";\", and load it into an empty database"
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

      def table_exists?
        BetterStructureSql.connection(SchemaVersion).table_exists?(SchemaVersion.table_name)
      rescue ActiveRecord::NoDatabaseError
        false
      end
    end
  end
end
