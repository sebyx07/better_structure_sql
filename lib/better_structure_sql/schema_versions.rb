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
      # first version can be stored twice that way.
      # The schema file or directory on disk is never modified.
      #
      # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database the schema was
      #   dumped from. Only its server version is read: this does not choose where the version is stored.
      # @param config [Configuration] Configuration naming the schema output path and the retention limit
      # @return [StoreResult] Result indicating stored or skipped
      # @raise [SchemaVersionError] If there is no schema to store, or no table to store it in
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
          content:, content_hash:, format_type:, pg_version:, output_mode: 'single_file', created_at: next_created_at, **attributes
        )
      end

      # Replaces the schema of a database with a stored version
      #
      # The database is purged first (every table and all data are dropped, the stored
      # schema versions included), so the stored schema loads into an empty database.
      # A version whose content was damaged is refused before that; SQL that fails to
      # load leaves the database without the schema it had. The application stays connected
      # to the database it was connected to, whichever one is replaced.
      #
      # @param version [SchemaVersion] Version to restore, already read from the database
      # @param db_config [ActiveRecord::DatabaseConfigurations::DatabaseConfig] Database to replace
      # @return [void]
      # @raise [SchemaVersionError] If the content does not match its hash; the database is unchanged
      # @raise [SchemaLoader::LoadError] If a statement fails
      def restore(version, db_config: ActiveRecord::Base.connection_db_config)
        content = version.content
        raise SchemaVersionError, damaged_version_message(version) unless version.hash_matches?(calculate_hash(content))

        application_db_config = ActiveRecord::Base.connection_db_config
        Dir.mktmpdir('schema_restore') do |directory|
          # Content holds the whole schema in load order, for a multi-file version too: its archive is not needed
          path = File.join(directory, "schema.#{version.format_type}")
          File.binwrite(path, content)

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
        latest_metadata&.content_hash if table_exists?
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
        limit = config.schema_versions_limit
        return 0 unless limit.positive? && table_exists?

        # Ranked from the newest: whatever another process stores or deletes meanwhile, a version
        # found beyond the limit stays beyond it. Two statements: MySQL has no LIMIT in a subquery.
        excess_ids = SchemaVersion.latest_first.offset(limit).ids
        SchemaVersion.where(id: excess_ids).delete_all
      end

      private

      def store_if_changed(connection, config)
        path = Rails.root.join(config.output_path)
        content = read_schema(path) if path.exist?
        raise SchemaVersionError, missing_schema_message(config.output_path) if content.blank?

        content_hash = calculate_hash(content)
        ensure_table_exists!

        # The common case, answered before anything expensive
        latest = latest_metadata
        return skip_result(latest) if latest&.hash_matches?(content_hash)

        attributes = { content:, content_hash:, format_type: format_type(path), pg_version: DatabaseVersion.detect(connection) }
        attributes.merge!(directory_attributes(path)) if path.directory?

        SchemaVersion.transaction do
          duplicate = duplicate_stored_meanwhile(latest, content_hash)
          next skip_result(duplicate) if duplicate

          version = store(**attributes)
          cleanup!(config:)
          StoreResult.new(skipped: false, version:, total_count: count)
        end
      end

      # What deduplication needs of the latest version, without its content and archive
      def latest_metadata
        SchemaVersion.latest_first.select(:id, :content_hash).first
      end

      # Waits for a process that is storing at this moment, then looks again
      #
      # Every process locks the version it found to be the latest, so the second one goes on
      # after the first one committed. There is nothing to lock before the first version: two
      # processes may then both store it, which costs no history.
      #
      # @return [SchemaVersion, nil] The version stored meanwhile, if it has the same content
      def duplicate_stored_meanwhile(latest, content_hash)
        return unless latest

        SchemaVersion.lock.where(id: latest.id).pick(:id)
        version = latest_metadata
        version if version&.hash_matches?(content_hash)
      end

      def skip_result(version)
        StoreResult.new(skipped: true, version_id: version.id, hash: version.content_hash, total_count: count)
      end

      def missing_schema_message(output_path)
        "No schema found at #{output_path}. Dump it first with: rails db:schema:dump_better"
      end

      def damaged_version_message(version)
        "Schema version #{version.id} is damaged: its content does not match its hash #{version.content_hash}. " \
          'The database was not changed'
      end

      # Versions are ranked by time everywhere. A server whose clock is behind must not file its version below
      # the latest one: the cleanup could delete it, and the next schema would be compared with the wrong version.
      def next_created_at
        [Time.current, SchemaVersion.maximum(:created_at)].compact.max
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

      # The text that is stored and hashed: the file, or what SchemaLoader loads from the directory. The manifest
      # is metadata, not schema.
      def read_schema(path)
        path.directory? ? SchemaLoader.read_directory(path) : path.read
      end

      def directory_attributes(path)
        {
          output_mode: 'multi_file',
          zip_archive: ZipGenerator.create_from_directory(path),
          file_count: SchemaLoader.sql_files(path).size
        }
      end

      def format_type(path)
        path.extname == '.rb' ? 'rb' : 'sql'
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
