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
      #   the files of the content; the database is unchanged
      # @raise [SchemaLoader::LoadError] If a statement fails
      def restore(version, db_config: ActiveRecord::Base.connection_db_config)
        damage = damage_of(version)
        raise SchemaVersionError, "Schema version #{version.id} is damaged: #{damage}. The database was not changed" if damage

        application_db_config = ActiveRecord::Base.connection_db_config
        Dir.mktmpdir('schema_restore') do |directory|
          path = write_version(version, directory)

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
        # Read once: a dump at this moment must not leave a version whose text and archive are two schemas
        files = read_files(path) if path.directory?
        content = files ? SchemaLoader.join(files) : (path.read if path.exist?)
        raise SchemaVersionError, missing_schema_message(config.output_path) if content.blank?

        content_hash = calculate_hash(content)
        pg_version = DatabaseVersion.detect(connection)
        ensure_table_exists!

        one_at_a_time do |versions|
          latest = versions.latest_first.select(:id, :content_hash, :created_at).first
          next skip_result(latest) if latest&.hash_matches?(content_hash) && damage_of(versions.find(latest.id)).nil?

          version = store(content:, content_hash:, pg_version:, created_at: created_after(latest&.created_at), **format_of(path, files))
          cleanup!(config:)
          StoreResult.new(skipped: false, version:, total_count: count)
        end
      end

      # Runs a block while no other process stores a version: they wait until its transaction has ended, or the
      # one of the caller that it is part of
      #
      # @yieldparam versions [ActiveRecord::Relation<SchemaVersion>] The versions stored so far
      def one_at_a_time
        # A job or a request may have cached what was stored before
        SchemaVersion.uncached do
          # Reads that lock see every committed version. Others see what was there when the transaction began, on
          # MySQL, and MariaDB refuses to lock what changed since. Without a version there is nothing to lock:
          # two processes that try, and then store, end in a deadlock.
          versions = SchemaVersion.lock.order(:id).pick(:id) ? SchemaVersion.lock : SchemaVersion.all

          SchemaVersion.transaction(requires_new: true) do
            wait_for_other_processes(versions)
            yield versions
          end
        end
      end

      def wait_for_other_processes(versions)
        connection = BetterStructureSql.connection(SchemaVersion)

        case connection.adapter_name
        when /postg/i
          # Reading the versions goes on
          connection.execute("LOCK TABLE #{SchemaVersion.quoted_table_name} IN SHARE ROW EXCLUSIVE MODE")
        when /sqlite/i
          # Changes nothing, but takes the write lock. A transaction that begins with reading fails if it has to wait for it
          SchemaVersion.where('1 = 0').update_all('id = id')
        else
          # LOCK TABLES would commit the transaction of the caller. The oldest version, not the latest: locking that
          # one locks the end of the table with it, where the process that is storing inserts
          versions.order(:id).pick(:id)
        end
      end

      def skip_result(version)
        StoreResult.new(skipped: true, version_id: version.id, hash: version.content_hash, total_count: count)
      end

      def missing_schema_message(output_path)
        "No schema found at #{output_path}. Dump it first with: rails db:schema:dump_better"
      end

      # What keeps a version from being restored as it was stored
      #
      # @return [String, nil] nil if nothing does
      def damage_of(version)
        # MySQL may have cut the content that was hashed
        return 'its content does not match its hash' unless version.hash_matches?(calculate_hash(version.content))
        return unless version.multi_file?

        archive_damage = archive_damage_of(version)
        "#{archive_damage}. #{text_advice(version)}" if archive_damage
      end

      def archive_damage_of(version)
        return 'it has no ZIP archive' unless version.zip_archive?

        files = ZipGenerator.read(version.zip_archive)
        'its ZIP archive holds other files than its text' unless texts_of(files).include?(version.content.b)
      rescue ZipGenerator::ZipError => e
        e.message
      end

      # The text of a directory as it is stored, and as it was up to version 0.3.1: files joined as they are, and
      # those of every directory with an underscore in its name
      def texts_of(files)
        names = files.keys.select { |name| File.fnmatch?('*_*/*.sql', name, File::FNM_PATHNAME) }.sort_by { |name| name.split('/') }
        [SchemaLoader.join(files), files.values_at(*files.keys.grep('_header.sql'), *names).join("\n\n")]
      end

      def text_advice(version)
        'Its text is complete, but a file whose last statement has no ";" runs into the next one there. ' \
          "Save it with File.write('structure.sql', BetterStructureSql::SchemaVersion.find(#{version.id}).content), " \
          'add what is missing, and load it into an empty database'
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

      # @return [Hash<String, String>] Contents of all files of a directory by their relative paths
      def read_files(directory)
        names = Dir.glob('**/*', base: directory).select { |name| directory.join(name).file? }
        names.index_with { |name| directory.join(name).read }
      end

      # Writes what a restore loads: the file, or the directory a multi-file version was stored from
      #
      # @return [String] Path of the file or directory
      def write_version(version, directory)
        return version.extract_zip_to_directory(File.join(directory, 'schema')) if version.multi_file?

        File.join(directory, "schema.#{version.format_type}").tap { |path| File.binwrite(path, version.content) }
      end

      # @param files [Hash, nil] Contents of the files, if the schema is a directory
      def format_of(path, files)
        return { format_type: path.extname == '.rb' ? 'rb' : 'sql' } unless files

        {
          format_type: 'sql',
          output_mode: 'multi_file',
          zip_archive: ZipGenerator.create_from_file_map(files),
          file_count: SchemaLoader.in_load_order(files.keys).size
        }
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
