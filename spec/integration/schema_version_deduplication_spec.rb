# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Schema version deduplication', type: :integration do
  let(:connection)  { ActiveRecord::Base.connection }
  let(:config)      { BetterStructureSql.configuration }
  let(:temp_dir)    { Pathname.new(Dir.mktmpdir) }
  let(:output_path) { temp_dir.join('db', 'structure.sql') }

  before do
    # Stub Rails.root
    rails_double = double('Rails', root: temp_dir)
    stub_const('Rails', rails_double)

    # Configure for single-file mode by default
    config.output_path = output_path
    config.enable_schema_versions = true
    config.schema_versions_limit = 10

    # Create directory and write schema file
    FileUtils.mkdir_p(output_path.dirname)
    File.write(output_path, 'SELECT 1; -- Schema content v1')
  end

  after do
    BetterStructureSql.reset_configuration
    FileUtils.rm_rf(temp_dir)
  end

  describe 'duplicate detection' do
    it 'stores first version when no previous versions exist' do
      result = BetterStructureSql::SchemaVersions.store_current(connection)

      expect(result.stored?).to be true
      expect(result.skipped?).to be false
      expect(result.version).to be_persisted
      expect(result.version.content_hash).to be_present
      expect(result.version.content_hash).to match(/\A[a-f0-9]{32}\z/)
      expect(BetterStructureSql::SchemaVersion.count).to eq(1)
      expect(result.total_count).to eq(1)
    end

    it 'skips storage when hash matches latest version' do
      # Store initial version
      initial_result = BetterStructureSql::SchemaVersions.store_current(connection)
      initial_id = initial_result.version.id
      initial_hash = initial_result.version.content_hash

      # Attempt to store again without schema changes
      result = BetterStructureSql::SchemaVersions.store_current(connection)

      expect(result.skipped?).to be true
      expect(result.stored?).to be false
      expect(result.version_id).to eq(initial_id)
      expect(result.hash).to eq(initial_hash)
      expect(result.total_count).to eq(1)
      expect(BetterStructureSql::SchemaVersion.count).to eq(1) # Still only one version
    end

    # MySQL without strict mode cut a schema larger than its column, and kept the hash of the whole
    it 'stores the schema again when the content of the latest version was cut off' do
      damaged = BetterStructureSql::SchemaVersions.store_current(connection).version
      damaged.update_columns(content: '-- Schema')

      result = BetterStructureSql::SchemaVersions.store_current(connection)

      expect(result.stored?).to be true
      expect(result.version.reload.content).to eq('SELECT 1; -- Schema content v1')
      expect(BetterStructureSql::SchemaVersions.store_current(connection)).to have_attributes(skipped?: true, version_id: result.version_id)
    end

    it 'stores new version when hash differs' do
      # Store initial version
      initial_result = BetterStructureSql::SchemaVersions.store_current(connection)
      initial_hash = initial_result.version.content_hash

      # Change schema content
      File.write(output_path, 'SELECT 1; -- Schema content v2')

      # Attempt to store again with changes
      result = BetterStructureSql::SchemaVersions.store_current(connection)

      expect(result.stored?).to be true
      expect(result.skipped?).to be false
      expect(result.version.content_hash).not_to eq(initial_hash)
      expect(result.total_count).to eq(2)
      expect(BetterStructureSql::SchemaVersion.count).to eq(2)
    end

    it 'raises instead of reporting a skip when the schema file does not exist' do
      File.delete(output_path)

      expect { BetterStructureSql::SchemaVersions.store_current(connection) }
        .to raise_error(BetterStructureSql::SchemaVersionError, /No schema found at .*structure\.sql/)
    end

    it 'raises when there is nothing in the schema file or directory' do
      File.write(output_path, "\n")
      expect { BetterStructureSql::SchemaVersions.store_current(connection) }
        .to raise_error(BetterStructureSql::SchemaVersionError, /No schema found at .*structure\.sql/)

      config.output_path = temp_dir.join('db', 'schema')
      FileUtils.mkdir_p(config.output_path)
      expect { BetterStructureSql::SchemaVersions.store_current(connection) }
        .to raise_error(BetterStructureSql::SchemaVersionError, /No schema found at .*schema/)
    end

    it 'treats the most recently inserted version as latest when timestamps tie' do
      timestamp = Time.current.change(usec: 0)
      first = BetterStructureSql::SchemaVersions.store_current(connection).version
      File.write(output_path, 'SELECT 1; -- Schema content v2')
      second = BetterStructureSql::SchemaVersions.store_current(connection).version
      BetterStructureSql::SchemaVersion.where(id: [first.id, second.id]).update_all(created_at: timestamp)

      expect(BetterStructureSql::SchemaVersions.latest.id).to eq(second.id)
      expect(BetterStructureSql::SchemaVersions.store_current(connection).skipped?).to be true
    end
  end

  describe 'multi-file mode deduplication' do
    let(:multi_file_path) { temp_dir.join('db', 'schema') }

    before do
      config.output_path = multi_file_path

      # Create multi-file directory structure
      FileUtils.mkdir_p(multi_file_path.join('01_tables'))
      File.write(multi_file_path.join('_header.sql'), 'SELECT 1;')
      File.write(multi_file_path.join('01_tables', '000001.sql'), 'CREATE TABLE users (id serial);')
    end

    it 'detects duplicates in multi-file mode' do
      # Store initial version
      initial_result = BetterStructureSql::SchemaVersions.store_current(connection)
      expect(initial_result.stored?).to be true

      # Recreate directory with same content
      FileUtils.rm_rf(multi_file_path)
      FileUtils.mkdir_p(multi_file_path.join('01_tables'))
      File.write(multi_file_path.join('_header.sql'), 'SELECT 1;')
      File.write(multi_file_path.join('01_tables', '000001.sql'), 'CREATE TABLE users (id serial);')

      # Attempt to store again
      result = BetterStructureSql::SchemaVersions.store_current(connection)

      expect(result.skipped?).to be true
      expect(BetterStructureSql::SchemaVersion.count).to eq(1)
    end

    it 'detects changes in multi-file mode' do
      # Store initial version
      initial_result = BetterStructureSql::SchemaVersions.store_current(connection)
      initial_hash = initial_result.version.content_hash

      # Recreate directory with different content
      FileUtils.rm_rf(multi_file_path)
      FileUtils.mkdir_p(multi_file_path.join('01_tables'))
      File.write(multi_file_path.join('_header.sql'), '-- Header v2') # Changed
      File.write(multi_file_path.join('01_tables', '000001.sql'), 'CREATE TABLE users (id serial);')

      # Attempt to store with changes
      result = BetterStructureSql::SchemaVersions.store_current(connection)

      expect(result.stored?).to be true
      expect(result.version.content_hash).not_to eq(initial_hash)
      expect(BetterStructureSql::SchemaVersion.count).to eq(2)
    end

    it 'stores the files the loader loads, in its order, and their MD5' do
      FileUtils.mkdir_p(multi_file_path.join('20_migrations'))
      File.write(multi_file_path.join('20_migrations', '000001.sql'), "INSERT 1;\n")
      File.write(multi_file_path.join('01_tables', '~1-cars.sql'), "CREATE TABLE cars ();\n")
      File.write(multi_file_path.join('_manifest.json'), '{}')
      FileUtils.mkdir_p(multi_file_path.join('my_notes'))
      File.write(multi_file_path.join('my_notes', 'not_loaded.sql'), 'DROP TABLE users;')

      version = BetterStructureSql::SchemaVersions.store_current(connection).version

      expect(version.content).to eq(
        "SELECT 1;\n\nCREATE TABLE users (id serial);\n\nCREATE TABLE cars ();\n\n\nINSERT 1;\n"
      )
      expect(version.content_hash).to eq(Digest::MD5.hexdigest(version.content))
      expect(version.file_count).to eq(4)
    end

    it 'stores hand-written files of a numbered directory, and a new version when only they change' do
      custom_file = multi_file_path.join('30_custom', 'grants.sql')
      FileUtils.mkdir_p(custom_file.dirname)
      File.write(custom_file, 'GRANT SELECT ON users TO reporting;')
      first = BetterStructureSql::SchemaVersions.store_current(connection).version

      expect(first.content).to end_with("\n\nGRANT SELECT ON users TO reporting;")
      expect(first.file_count).to eq(3)
      first.extract_zip_to_directory(temp_dir.join('archive'))
      expect(BetterStructureSql::SchemaLoader.sql_files(temp_dir.join('archive')).map { |file| temp_dir.join('archive', file).read }.join("\n\n"))
        .to eq(first.content)

      File.write(custom_file, 'GRANT SELECT ON users TO auditors;')
      expect(BetterStructureSql::SchemaVersions.store_current(connection).stored?).to be true
    end

    it 'stores the schema again when a restore would refuse the archive of the latest version' do
      latest = BetterStructureSql::SchemaVersions.store_current(connection).version
      other_archive = BetterStructureSql::ZipGenerator.create_from_file_map('01_tables/000001.sql' => 'CREATE TABLE cars (id serial);')

      [latest.zip_archive[0, 50], other_archive, nil].each do |zip_archive|
        latest.update_columns(zip_archive:)

        result = BetterStructureSql::SchemaVersions.store_current(connection)

        expect(result.stored?).to be true
        latest = result.version.reload
        expect(BetterStructureSql::ZipGenerator.read(latest.zip_archive).keys).to contain_exactly('_header.sql', '01_tables/000001.sql')
        expect(BetterStructureSql::SchemaVersions.store_current(connection)).to have_attributes(skipped?: true, version_id: latest.id)
      end
    end

    it 'stores a version of its own when the schema moves from a file to a directory with the same text' do
      config.output_path = output_path
      File.write(output_path, "SELECT 1;\n\nCREATE TABLE users (id serial);")
      single = BetterStructureSql::SchemaVersions.store_current(connection).version
      config.output_path = multi_file_path

      multi = BetterStructureSql::SchemaVersions.store_current(connection)

      expect(multi).to have_attributes(stored?: true, hash: single.content_hash)
      expect(multi.version).to be_multi_file
    end

    # With a limit of 1 the cleanup would delete the only version a restore accepts
    it 'stores nothing a restore would refuse, and keeps the version before' do
      config.schema_versions_limit = 1
      before = BetterStructureSql::SchemaVersions.store_current(connection).version
      stub_const('BetterStructureSql::ZipGenerator::MAX_NAME_BYTES', 30)
      File.write(multi_file_path.join("#{'long' * 10}.txt"), 'a name longer than an archive may have')
      File.write(multi_file_path.join('_header.sql'), 'SELECT 2;')

      expect { BetterStructureSql::SchemaVersions.store_current(connection) }
        .to raise_error(BetterStructureSql::SchemaVersionError, /not stored.*could not be restored: Unsafe/)
      expect(BetterStructureSql::SchemaVersion.ids).to eq([before.id])
    end

    it 'names the file that a load would refuse to read' do
      File.write(multi_file_path.join('01_tables/000001.sql'), "CREATE TABLE cars (id bigint);\n\nCREATE TABLE users (name text DEFAULT 'abc")

      expect { BetterStructureSql::SchemaVersions.store_current(connection) }
        .to raise_error(BetterStructureSql::SchemaVersionError, %r{not stored.*could not be restored: 01_tables/000001\.sql:3: .*ends within a string})
      expect(BetterStructureSql::SchemaVersion.count).to eq(0)
    end

    # The files of two dumps
    it 'stores nothing of a directory whose dump was interrupted' do
      File.write(multi_file_path.join('_header.sql'), BetterStructureSql::FileWriter.const_get(:UNFINISHED_HEADER, false))

      expect { BetterStructureSql::SchemaVersions.store_current(connection) }
        .to raise_error(BetterStructureSql::SchemaVersionError, /not stored.*could not be restored: _header\.sql:1: .*ends within a comment/)
      expect(BetterStructureSql::SchemaVersion.count).to eq(0)
    end

    it 'refuses a directory that is larger than an archive may be, before it reads the files' do
      stub_const('BetterStructureSql::ZipGenerator::MAX_UNCOMPRESSED_SIZE', 1_000)
      File.write(multi_file_path.join('notes.txt'), 'x' * 2_000)
      allow(File).to receive(:read).and_call_original

      expect { BetterStructureSql::SchemaVersions.store_current(connection) }
        .to raise_error(BetterStructureSql::FileError, /holds \d+ bytes, more than a schema version may \(1000\)/)
      expect(File).not_to have_received(:read).with(a_string_including('notes.txt'))
    end

    it 'stores nothing that this server could not extract, as a.sql and A.sql on a disk that takes them for one' do
      allow(BetterStructureSql::ZipGenerator).to receive(:extract_to_directory).and_wrap_original do |original, zip, directory|
        original.call(zip, directory)
        File.delete(File.join(directory, '01_tables/000001.sql'))
      end

      expect { BetterStructureSql::SchemaVersions.store_current(connection) }
        .to raise_error(BetterStructureSql::SchemaVersionError, /not stored.*overwrite each other on this file system/)
      expect(BetterStructureSql::SchemaVersion.count).to eq(0)
    end

    it 'does not skip for a version that this server could not extract' do
      first = BetterStructureSql::SchemaVersions.store_current(connection).version
      allow(BetterStructureSql::ZipGenerator).to receive(:extract_to_directory).and_wrap_original do |original, zip, directory|
        original.call(zip, directory)
        File.delete(File.join(directory, '01_tables/000001.sql')) if zip == first.zip_archive
      end
      File.rename(multi_file_path.join('01_tables/000001.sql'), multi_file_path.join('01_tables/000002.sql'))

      expect(BetterStructureSql::SchemaVersions.store_current(connection)).to have_attributes(stored?: true, hash: first.content_hash)
    end

    it 'stores the files behind a link to a directory, as a load reads them' do
      temp_dir.join('shared').mkpath
      temp_dir.join('shared/view.sql').write('CREATE VIEW v AS SELECT 1;')
      multi_file_path.join('30_custom').make_symlink(temp_dir.join('shared'))

      version = BetterStructureSql::SchemaVersions.store_current(connection).version

      expect(version.content).to end_with('CREATE VIEW v AS SELECT 1;')
      expect(BetterStructureSql::ZipGenerator.read(version.zip_archive)).to include('30_custom/view.sql' => 'CREATE VIEW v AS SELECT 1;')
    end

    it 'waits for a dump that is writing the directory' do
      reader = File.open(multi_file_path) do |dump|
        dump.flock(File::LOCK_EX)
        thread = Thread.new { BetterStructureSql::FileWriter.new.read_directory(multi_file_path) }
        expect(thread.join(0.3)).to be_nil

        File.write(multi_file_path.join('_header.sql'), 'SELECT 2;')
        thread
      end
      expect(reader.value).to include('_header.sql' => 'SELECT 2;')
    end

    it 'takes text and archive from one read of the files, also when a dump rewrites them meanwhile' do
      table_file = multi_file_path.join('01_tables', '000001.sql')
      allow(BetterStructureSql::SchemaLoader).to receive(:join).and_wrap_original do |original, files|
        original.call(files).tap { File.write(table_file, 'CREATE TABLE users (id serial, name text);') }
      end

      version = BetterStructureSql::SchemaVersions.store_current(connection).version

      expect(version.content).to end_with('CREATE TABLE users (id serial);')
      expect(BetterStructureSql::ZipGenerator.read(version.zip_archive)['01_tables/000001.sql']).to eq('CREATE TABLE users (id serial);')
    end

    it 'creates ZIP archive when storing multi-file schema' do
      result = BetterStructureSql::SchemaVersions.store_current(connection)

      expect(result.stored?).to be true
      expect(result.version.zip_archive).to be_present
      expect(result.version.file_count).to eq(2) # _header.sql + 01_tables/000001.sql
      expect(result.version.output_mode).to eq('multi_file')
    end
  end

  describe 'production workflow simulation' do
    it 'handles repeated deploys without schema changes' do
      # Deploy 1: Initial schema
      File.write(output_path, 'SELECT 1; -- Initial schema')
      result1 = BetterStructureSql::SchemaVersions.store_current(connection)
      expect(result1.stored?).to be true

      # Deploy 2: No changes
      result2 = BetterStructureSql::SchemaVersions.store_current(connection)
      expect(result2.skipped?).to be true

      # Deploy 3: No changes
      result3 = BetterStructureSql::SchemaVersions.store_current(connection)
      expect(result3.skipped?).to be true

      # Only 1 version stored
      expect(BetterStructureSql::SchemaVersion.count).to eq(1)
    end

    it 'tracks actual schema evolution across deploys' do
      stored_results = []

      # Deploy 1: Initial schema
      File.write(output_path, 'SELECT 1; -- Schema v1')
      stored_results << BetterStructureSql::SchemaVersions.store_current(connection)

      # Deploy 2: No changes (skipped)
      BetterStructureSql::SchemaVersions.store_current(connection)

      # Deploy 3: Migration adds table
      File.write(output_path, "-- Schema v1\nCREATE TABLE posts (id serial);")
      stored_results << BetterStructureSql::SchemaVersions.store_current(connection)

      # Deploy 4: No changes (skipped)
      BetterStructureSql::SchemaVersions.store_current(connection)

      # Deploy 5: Migration adds another table
      File.write(output_path, "-- Schema v1\nCREATE TABLE posts (id serial);\nCREATE TABLE comments (id serial);")
      stored_results << BetterStructureSql::SchemaVersions.store_current(connection)

      # Only 3 versions stored (deploys with actual changes)
      expect(BetterStructureSql::SchemaVersion.count).to eq(3)
      expect(stored_results.count(&:stored?)).to eq(3)

      # Each stored version has different hash
      hashes = stored_results.map { |r| r.version.content_hash }
      expect(hashes.uniq.count).to eq(3)
    end

    it 'tracks version count correctly across mixed operations' do
      # Store 3 unique versions
      File.write(output_path, 'SELECT 1; -- v1')
      r1 = BetterStructureSql::SchemaVersions.store_current(connection)
      expect(r1.total_count).to eq(1)

      File.write(output_path, 'SELECT 1; -- v2')
      r2 = BetterStructureSql::SchemaVersions.store_current(connection)
      expect(r2.total_count).to eq(2)

      File.write(output_path, 'SELECT 1; -- v3')
      r3 = BetterStructureSql::SchemaVersions.store_current(connection)
      expect(r3.total_count).to eq(3)

      # Skip duplicate
      r4 = BetterStructureSql::SchemaVersions.store_current(connection)
      expect(r4.skipped?).to be true
      expect(r4.total_count).to eq(3)

      # Store another
      File.write(output_path, 'SELECT 1; -- v4')
      r5 = BetterStructureSql::SchemaVersions.store_current(connection)
      expect(r5.total_count).to eq(4)
    end
  end

  describe 'schema on disk' do
    let(:multi_file_path) { temp_dir.join('db', 'schema') }

    before do
      config.output_path = multi_file_path

      # Create multi-file directory structure
      FileUtils.mkdir_p(multi_file_path.join('01_tables'))
      File.write(multi_file_path.join('_header.sql'), '-- Header')
      File.write(multi_file_path.join('01_tables', '000001.sql'), 'CREATE TABLE users (id serial);')
    end

    def files_on_disk
      Dir.glob(multi_file_path.join('**', '*')).select { |path| File.file?(path) }.sort.index_with { |path| File.read(path) }
    end

    it 'leaves the multi-file directory untouched after storing its ZIP archive' do
      files_before = files_on_disk

      result = BetterStructureSql::SchemaVersions.store_current(connection)

      expect(result.stored?).to be true
      expect(result.version.zip_archive).to be_present
      expect(files_on_disk).to eq(files_before)
    end

    it 'skips a second store of the same directory' do
      BetterStructureSql::SchemaVersions.store_current(connection)

      result = BetterStructureSql::SchemaVersions.store_current(connection)

      expect(result.skipped?).to be true
      expect(Dir.exist?(multi_file_path)).to be true
    end

    it 'does not delete single file after storing' do
      config.output_path = output_path # Switch back to single-file mode
      File.write(output_path, 'SELECT 1; -- Schema')

      result = BetterStructureSql::SchemaVersions.store_current(connection)

      expect(result.stored?).to be true
      expect(result.version.zip_archive).to be_nil
      expect(File.exist?(output_path)).to be true
    end

    it 'reads the schema from the given configuration' do
      other_config = BetterStructureSql::Configuration.new
      other_config.output_path = output_path

      result = BetterStructureSql::SchemaVersions.store_current(connection, config: other_config)

      expect(result.version.output_mode).to eq('single_file')
      expect(result.version.content).to eq('SELECT 1; -- Schema content v1')
    end
  end

  describe 'retention cleanup' do
    it 'deletes exactly the oldest versions beyond the limit' do
      ids = Array.new(5) do |i|
        File.write(output_path, "SELECT #{i};")
        BetterStructureSql::SchemaVersions.store_current(connection).version.id
      end
      config.schema_versions_limit = 2

      expect(BetterStructureSql::SchemaVersions.cleanup!).to eq(3)
      expect(BetterStructureSql::SchemaVersion.order(:id).pluck(:id)).to eq(ids.last(2))
    end

    it 'does not load version content while deleting' do
      3.times do |i|
        File.write(output_path, "SELECT #{i};")
        BetterStructureSql::SchemaVersions.store_current(connection)
      end
      config.schema_versions_limit = 1
      allow(BetterStructureSql::SchemaVersion).to receive(:instantiate).and_call_original

      BetterStructureSql::SchemaVersions.cleanup!

      expect(BetterStructureSql::SchemaVersion).not_to have_received(:instantiate)
    end
  end

  describe 'a server whose clock is behind the one that stored the latest version' do
    let!(:ahead) do
      BetterStructureSql::SchemaVersions.store_current(connection).version.tap { |version| version.update_columns(created_at: 5.minutes.from_now) }
    end

    before { File.write(output_path, 'SELECT 1; -- Schema content v2') }

    it 'keeps the version it stored, and deletes the older one' do
      config.schema_versions_limit = 1

      result = BetterStructureSql::SchemaVersions.store_current(connection)

      expect(result).to have_attributes(stored?: true, total_count: 1)
      expect(BetterStructureSql::SchemaVersion.ids).to eq([result.version_id])
    end

    it 'compares the next schema with the version it stored' do
      second = BetterStructureSql::SchemaVersions.store_current(connection)
      expect(BetterStructureSql::SchemaVersions.store_current(connection)).to have_attributes(skipped?: true, version_id: second.version_id)

      File.write(output_path, ahead.content)
      expect(BetterStructureSql::SchemaVersions.store_current(connection).stored?).to be true
    end
  end

  # Each process has a connection of its own, and sees only what the others committed
  shared_examples 'one version for all processes' do
    # Joined first: a thread still waiting could commit a version after the table is emptied
    after do
      @resume&.push(true)
      @other_process&.join
    ensure
      BetterStructureSql::SchemaVersion.delete_all
    end

    # With the query cache on, as in a job
    def store_in_another_process
      @other_process = Thread.new do
        BetterStructureSql::SchemaVersion.cache { BetterStructureSql::SchemaVersions.store_current }
      ensure
        [ActiveRecord::Base, BetterStructureSql::SchemaVersion].each { |model| model.connection_pool.release_connection }
      end
    end

    # Holds the other process when it is about to wait for its turn
    #
    # @return [Queue] Lets it go on when something is pushed
    def store_in_another_process_and_pause
      this_process = Thread.current
      paused = Queue.new
      @resume = resume = Queue.new
      subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |event|
        next if Thread.current == this_process || !event.payload[:sql].match?(pause_before)

        ActiveSupport::Notifications.unsubscribe(subscriber)
        paused << true
        resume.pop
      end
      store_in_another_process
      Timeout.timeout(20) { paused.pop }
      resume
    end

    # Not more often: MySQL answers from a cache until nobody has asked for 0.1 seconds
    def wait_until_blocking_another_connection
      Timeout.timeout(20) { sleep 0.2 until version_connection.select_value(waiting_connections).to_i.positive? }
    end

    def store_current_while_another_process_waits
      BetterStructureSql::SchemaVersion.transaction do
        BetterStructureSql::SchemaVersions.store_current(connection).tap do
          yield
          wait_until_blocking_another_connection
        end
      end
    end

    it 'stores the same new schema once' do
      BetterStructureSql::SchemaVersions.store_current(connection)
      File.write(output_path, 'SELECT 1; -- Schema content v2')

      stored = store_current_while_another_process_waits { store_in_another_process }

      expect(stored.stored?).to be true
      expect(@other_process.value).to have_attributes(skipped?: true, version_id: stored.version_id, total_count: 2)
      expect(BetterStructureSql::SchemaVersion.count).to eq(2)
    end

    it 'does so for a process that read the latest version before the one that is the latest now' do
      BetterStructureSql::SchemaVersions.store_current(connection)
      File.write(output_path, 'SELECT 1; -- Schema content v3')
      resume = store_in_another_process_and_pause
      content = 'SELECT 1; -- Schema content v2'
      BetterStructureSql::SchemaVersions.store(content:, content_hash: Digest::MD5.hexdigest(content), format_type: 'sql', pg_version: '1')

      stored = store_current_while_another_process_waits { resume << true }

      expect(stored.stored?).to be true
      expect(@other_process.value).to have_attributes(skipped?: true, version_id: stored.version_id, total_count: 3)
    end

    it 'stores what is on disk when it is its turn, not what was there when it was called' do
      BetterStructureSql::SchemaVersions.store_current(connection)
      File.write(output_path, 'SELECT 1; -- Schema content v2')
      resume = store_in_another_process_and_pause
      File.write(output_path, 'SELECT 1; -- Schema content v3')
      stored = BetterStructureSql::SchemaVersions.store_current(connection)
      resume << true

      expect(@other_process.value).to have_attributes(skipped?: true, version_id: stored.version_id)
      expect(BetterStructureSql::SchemaVersion.count).to eq(2)
    end

    # From its first read on, such a transaction sees the rows of that moment on MySQL
    it 'does so in a transaction of the caller that has read the versions before' do
      skip 'MariaDB refuses it: "Record has changed since last read"' if version_connection.try(:mariadb?)
      BetterStructureSql::SchemaVersions.store_current(connection)
      File.write(output_path, 'SELECT 1; -- Schema content v2')

      BetterStructureSql::SchemaVersion.transaction do
        expect(BetterStructureSql::SchemaVersion.count).to eq(1)
        store_in_another_process
        stored = @other_process.value

        expect(stored.stored?).to be true
        expect(BetterStructureSql::SchemaVersions.store_current(connection)).to have_attributes(skipped?: true, version_id: stored.version_id)
      end
    end

    it 'deletes what others stored meanwhile as well, in such a transaction' do
      skip 'MariaDB refuses it: "Record has changed since last read"' if version_connection.try(:mariadb?)
      config.schema_versions_limit = 1
      BetterStructureSql::SchemaVersions.store_current(connection)
      File.write(output_path, 'SELECT 1; -- Schema content v2')

      BetterStructureSql::SchemaVersion.transaction do
        expect(BetterStructureSql::SchemaVersion.count).to eq(1)
        store_in_another_process
        @other_process.join
        File.write(output_path, 'SELECT 1; -- Schema content v3')

        expect(BetterStructureSql::SchemaVersions.store_current(connection)).to have_attributes(stored?: true, total_count: 1)
      end
      expect(BetterStructureSql::SchemaVersion.pluck(:content)).to eq(['SELECT 1; -- Schema content v3'])
    end
  end

  # Threads would not show it: they share the one connection of an in-memory database
  it 'takes the write lock of SQLite first, because a transaction that has read cannot wait for it' do
    skip 'SQLite only' unless connection.adapter_name.match?(/sqlite/i)
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') { |event| statements << event.payload[:sql] }

    BetterStructureSql::SchemaVersions.store_current(connection)

    expect(statements.grep_v(/\A(?:BEGIN|SAVEPOINT|SELECT sqlite_version)/i).first).to start_with('UPDATE "better_structure_sql_schema_versions"')
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  describe 'several processes storing at once on PostgreSQL' do
    let(:version_connection) { connection }
    # Not pg_stat_activity: a transaction sees one snapshot of it
    let(:pause_before)        { /\ASELECT .*relname.*schema_versions/m } # Whether the table exists, the last question before the lock
    let(:waiting_connections) { 'SELECT count(*) FROM pg_locks WHERE NOT granted AND pg_backend_pid() = ANY (pg_blocking_pids(pid))' }

    before do
      skip 'requires a PostgreSQL DATABASE_URL: in-memory SQLite has one connection' unless connection.adapter_name.match?(/postg/i)
      DatabaseCleaner.clean
    end

    it_behaves_like 'one version for all processes'

    it 'refuses to store in a transaction that cannot see what others stored since it began' do
      BetterStructureSql::SchemaVersion.transaction(isolation: :repeatable_read) do
        expect { BetterStructureSql::SchemaVersions.store_current(connection) }
          .to raise_error(BetterStructureSql::SchemaVersionError, /repeatable read transaction does not see.*outside of it/)
      end
      expect(BetterStructureSql::SchemaVersion.count).to eq(0)
    end
  end

  # BSS_MYSQL_URL=mysql2://root:root@127.0.0.1:3306, with DB_ADAPTER=mysql2 and BUNDLE_GEMFILE=gemfiles/matrix.gemfile
  describe 'several processes storing at once on MySQL' do
    let(:version_connection) { BetterStructureSql.connection(BetterStructureSql::SchemaVersion) }
    let(:pause_before)        { /\ASELECT .*schema_versions.* FOR UPDATE/ }
    let(:waiting_connections) { "SELECT count(*) FROM information_schema.innodb_trx WHERE trx_state = 'LOCK WAIT'" }
    let(:database)            { "bss_store_#{SecureRandom.hex(6)}" }

    # The table of the versions moves to a database of its own, as an application can configure it
    around do |example|
      next example.run if ENV['BSS_MYSQL_URL'].blank?

      server = ENV.fetch('BSS_MYSQL_URL')
      model = BetterStructureSql::SchemaVersion
      model.establish_connection(server)
      BetterStructureSql.connection(model).create_database(database)
      model.establish_connection("#{server}/#{database}")
      CreateBetterStructureSqlSchemaVersions.new.exec_migration(BetterStructureSql.connection(model), :up)
      model.reset_column_information
      example.run
    ensure
      if server
        BetterStructureSql.connection(model).drop_database(database)
        model.remove_connection
        model.reset_column_information
      end
    end

    before { skip 'needs a MySQL server (BSS_MYSQL_URL)' if ENV['BSS_MYSQL_URL'].blank? }

    it_behaves_like 'one version for all processes'
  end

  # With a limit of 1 the cleanup would delete the only version a restore accepts
  describe 'a schema that a restore would refuse' do
    before { config.schema_versions_limit = 1 }

    {
      'a file that was cut off in a string' => ["CREATE TABLE cars (id bigint);\nCREATE TABLE users (name text DEFAULT 'abc", /ends within a string/],
      'a file that was cut off in a comment' => ["CREATE TABLE cars (id bigint);\n/* A dump into", /ends within a comment/],
      'an unfinished merge' => ["CREATE TABLE cars (id bigint);\n<<<<<<< HEAD\nCREATE TABLE cars (id bigint);\n=======\n>>>>>>> main\n", /markers of a merge conflict/],
      'a file of comments only' => ['-- Schema', /no statement/],
      'a dump of MySQL' => ["SET foreign_key_checks = 0;\nCREATE TABLE cars (id bigint);\n", /dump of another database/]
    }.each do |description, (content, reason)|
      it "is not stored when it is #{description}, and the version before stays" do
        File.write(output_path, 'CREATE TABLE cars (id bigint);')
        before = BetterStructureSql::SchemaVersions.store_current(connection).version
        File.write(output_path, content)

        expect { BetterStructureSql::SchemaVersions.store_current(connection) }
          .to raise_error(BetterStructureSql::SchemaVersionError, /The schema was not stored, because it could not be restored: .*#{reason}/)
        expect(BetterStructureSql::SchemaVersion.ids).to eq([before.id])
      end
    end

    it 'is stored when a string, a comment or a function has a line that looks like a marker of a merge' do
      mail = "CREATE TABLE cars (id bigint);\nCREATE FUNCTION f() RETURNS text LANGUAGE sql AS $$ SELECT '\n>>>>>>> forwarded message\n' $$;\n" \
             "COMMENT ON TABLE cars IS 'see\n<<<<<<< HEAD\nabove';\n"
      File.write(output_path, mail)
      expect(BetterStructureSql::SchemaVersions.store_current(connection)).to be_stored

      File.write(output_path, mail.sub('forwarded message', "a\n<<<<<<< b\n=======\n>>>>>>> c"))
      expect { BetterStructureSql::SchemaVersions.store_current(connection) }.to raise_error(BetterStructureSql::SchemaVersionError, /markers of a merge conflict/)
    end

    it 'is not stored when it is Ruby that does not parse' do
      config.output_path = File.join(temp_dir, 'schema.rb')
      File.write(config.output_path, "ActiveRecord::Schema.define do\n")

      expect { BetterStructureSql::SchemaVersions.store_current(connection) }
        .to raise_error(BetterStructureSql::SchemaVersionError, /not stored.*schema\.rb:\d+: .*syntax error/m)
      expect(BetterStructureSql::SchemaVersion.count).to eq(0)
    end

    # An earlier release did not ask
    it 'is refused also when the latest version is the same' do
      content = "CREATE TABLE cars (id bigint);\n/* A dump into"
      File.write(output_path, content)
      BetterStructureSql::SchemaVersions.store(content:, content_hash: Digest::MD5.hexdigest(content), format_type: 'sql', pg_version: '1')

      expect { BetterStructureSql::SchemaVersions.store_current(connection) }
        .to raise_error(BetterStructureSql::SchemaVersionError, /not stored.*ends within a comment/)
    end
  end

  describe 'retention with deduplication' do
    before do
      config.schema_versions_limit = 3
    end

    it 'takes the limit from the given configuration' do
      other_config = BetterStructureSql::Configuration.new
      other_config.output_path = output_path
      other_config.schema_versions_limit = 1

      results = %w[v1 v2].map do |content|
        File.write(output_path, content)
        BetterStructureSql::SchemaVersions.store_current(connection, config: other_config)
      end

      expect(results.last.total_count).to eq(1)
      expect(BetterStructureSql::SchemaVersion.ids).to eq([results.last.version_id])
    end

    it 'stores nothing when the cleanup fails, also in a transaction of the caller' do
      allow(BetterStructureSql::SchemaVersions).to receive(:delete_excess).and_raise(ActiveRecord::StatementInvalid, 'lost connection')

      # Counted before the caller's transaction ends: it goes on after rescuing the error, and commits
      BetterStructureSql::SchemaVersion.transaction do
        expect { BetterStructureSql::SchemaVersions.store_current(connection) }.to raise_error(ActiveRecord::StatementInvalid)
        expect(BetterStructureSql::SchemaVersion.count).to eq(0)
      end
    end

    it 'retains only unique versions within limit' do
      # Store 5 unique versions
      5.times do |i|
        File.write(output_path, "SELECT #{i};")
        BetterStructureSql::SchemaVersions.store_current(connection)
      end

      # Only 3 most recent retained
      expect(BetterStructureSql::SchemaVersion.count).to eq(3)

      # All have different hashes
      hashes = BetterStructureSql::SchemaVersion.pluck(:content_hash)
      expect(hashes.uniq.count).to eq(3)
    end

    it 'does not count skipped attempts toward retention limit' do
      config.schema_versions_limit = 2

      # Store 3 unique versions
      File.write(output_path, 'SELECT 1; -- v1')
      BetterStructureSql::SchemaVersions.store_current(connection)

      File.write(output_path, 'SELECT 1; -- v2')
      v2 = BetterStructureSql::SchemaVersions.store_current(connection)

      File.write(output_path, 'SELECT 1; -- v3')
      v3 = BetterStructureSql::SchemaVersions.store_current(connection)

      # Oldest version (v1) deleted by retention
      expect(BetterStructureSql::SchemaVersion.count).to eq(2)
      expect(BetterStructureSql::SchemaVersion.pluck(:id)).to contain_exactly(v2.version.id, v3.version.id)

      # Attempt to store duplicate of v3 (skipped, no cleanup)
      result = BetterStructureSql::SchemaVersions.store_current(connection)
      expect(result.skipped?).to be true

      # Still only 2 versions
      expect(BetterStructureSql::SchemaVersion.count).to eq(2)
    end

    it 'cleanup only runs when storage occurs' do
      config.schema_versions_limit = 2

      # Store 2 versions
      File.write(output_path, 'SELECT 1; -- v1')
      BetterStructureSql::SchemaVersions.store_current(connection)

      File.write(output_path, 'SELECT 1; -- v2')
      BetterStructureSql::SchemaVersions.store_current(connection)

      expect(BetterStructureSql::SchemaVersion.count).to eq(2)

      # Skip duplicate (no cleanup triggered)
      initial_count = BetterStructureSql::SchemaVersion.count
      result = BetterStructureSql::SchemaVersions.store_current(connection)
      expect(result.skipped?).to be true
      expect(BetterStructureSql::SchemaVersion.count).to eq(initial_count)

      # Store new version (cleanup triggered, oldest deleted)
      File.write(output_path, 'SELECT 1; -- v3')
      v3 = BetterStructureSql::SchemaVersions.store_current(connection)
      expect(v3.stored?).to be true
      expect(BetterStructureSql::SchemaVersion.count).to eq(2)
    end
  end

  describe 'hash consistency' do
    it 'produces same hash for identical content' do
      File.write(output_path, 'SELECT 1; -- Identical schema')

      r1 = BetterStructureSql::SchemaVersions.store_current(connection)
      hash1 = r1.version.content_hash

      File.delete(output_path)
      File.write(output_path, 'SELECT 1; -- Identical schema')

      r2 = BetterStructureSql::SchemaVersions.store_current(connection)

      expect(r2.skipped?).to be true
      expect(r2.hash).to eq(hash1)
    end

    it 'produces different hash for different content' do
      File.write(output_path, 'SELECT 1; -- Schema A')
      r1 = BetterStructureSql::SchemaVersions.store_current(connection)

      File.write(output_path, 'SELECT 1; -- Schema B')
      r2 = BetterStructureSql::SchemaVersions.store_current(connection)

      expect(r1.version.content_hash).not_to eq(r2.version.content_hash)
    end
  end
end
