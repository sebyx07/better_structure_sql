# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

RSpec.describe BetterStructureSql::SchemaVersions do
  let(:config) { BetterStructureSql::Configuration.new }

  def store(content = "CREATE TABLE users ();\n", **attributes)
    described_class.store(content:, content_hash: Digest::MD5.hexdigest(content), format_type: 'sql', pg_version: '17.2', **attributes)
  end

  delegate :find_by_hash, to: :described_class # A receiver would make Rails/DynamicFindBy take it for ActiveRecord's

  def statements
    recorded = []
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') { |event| recorded << event.payload[:sql] }
    yield
    recorded
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  describe '.store' do
    it 'stores the given version, its size and its line count' do
      version = store("CREATE TABLE a ();\nCREATE TABLE b ();", output_mode: 'multi_file', zip_archive: 'zip', file_count: 2).reload

      expect(version).to have_attributes(
        content: "CREATE TABLE a ();\nCREATE TABLE b ();", content_hash: Digest::MD5.hexdigest(version.content),
        format_type: 'sql', pg_version: '17.2', output_mode: 'multi_file', zip_archive: 'zip', file_count: 2,
        content_size: 37, line_count: 2, created_at: be_within(1.minute).of(Time.current)
      )
    end

    it 'stores a single file without an archive by default' do
      expect(store).to have_attributes(output_mode: 'single_file', zip_archive: nil, file_count: nil)
    end

    it 'refuses an option it does not know' do
      expect { store(zip: 'zip') }.to raise_error(ActiveModel::UnknownAttributeError, /unknown attribute 'zip'/)
    end

    it 'files an imported version at the time it is given' do
      latest = store('-- latest')
      store('-- imported', created_at: 1.year.ago)

      expect(described_class.latest).to eq(latest)
    end

    # Without strict mode MySQL cuts the value with a warning. No suite runs on MySQL, so its columns are simulated.
    context 'when MySQL gave a column 64 KB' do
      before do
        columns = [
          instance_double(ActiveRecord::ConnectionAdapters::Column, name: 'content', limit: 65_535),
          instance_double(ActiveRecord::ConnectionAdapters::Column, name: 'zip_archive', limit: 65_535)
        ]
        allow(BetterStructureSql::SchemaVersion.connection).to receive_messages(adapter_name: 'Trilogy', columns:)
      end

      it 'refuses a larger schema or archive before storing it, and says how to widen the columns' do
        [['é' * 32_768, nil], ['-- a', 'z' * 65_536]].each do |content, zip_archive|
          expect { store(content, zip_archive:) }.to raise_error(
            BetterStructureSql::SchemaVersionError,
            /65536 bytes.*65535.*change_column :better_structure_sql_schema_versions, :content, :text, limit: 16\.megabytes, null: false/m
          )
        end
        expect(described_class.count).to eq(0)
      end

      it 'stores a schema that just fits' do
        expect(store('x' * 65_535, zip_archive: 'z' * 65_535)).to be_persisted
      end
    end
  end

  describe 'reading' do
    let(:timestamp) { Time.utc(2026, 1, 1) }

    # The three newest versions share a timestamp, as versions of one second do on MySQL
    let!(:versions) do
      ['-- a', '-- b', '-- a', '-- c'].map { |content| store(content) }.each_with_index do |version, index|
        version.update_columns(created_at: index.zero? ? timestamp - 1.day : timestamp, format_type: index == 1 ? 'rb' : 'sql')
      end
    end

    it 'orders versions by age, the last one stored first when timestamps tie' do
      ids = versions.map(&:id)

      expect(described_class.latest.id).to eq(ids[3])
      expect(described_class.all_versions.map(&:id)).to eq(ids.reverse)
      expect(described_class.by_format('sql').map(&:id)).to eq([ids[3], ids[2], ids[0]])
      expect(find_by_hash(Digest::MD5.hexdigest('-- a')).id).to eq(ids[2])
      expect(BetterStructureSql::SchemaVersion.recent(2).map(&:id)).to eq([ids[3], ids[2]])
    end

    it 'finds by id and hash, and counts' do
      expect(described_class.find(versions[1].id)).to eq(versions[1])
      expect(described_class.find(0)).to be_nil
      expect(described_class.latest_hash).to eq(Digest::MD5.hexdigest('-- c'))
      expect(described_class.hash_exists?(Digest::MD5.hexdigest('-- b'))).to be true
      expect(described_class.hash_exists?(Digest::MD5.hexdigest('-- d'))).to be false
      expect(find_by_hash(Digest::MD5.hexdigest('-- d'))).to be_nil
      expect(described_class.count).to eq(4)
    end

    it 'reads the hash of the latest version without its content' do
      expect(statements { described_class.latest_hash }.join).not_to match(/\*|"content"|zip_archive/)
    end
  end

  describe 'without the schema versions table' do
    before { allow(BetterStructureSql::SchemaVersion.connection).to receive(:table_exists?).and_return(false) }

    it 'answers every query as if nothing was stored' do
      expect(described_class.latest).to be_nil
      expect(described_class.latest_hash).to be_nil
      expect(described_class.all_versions).to eq([])
      expect(described_class.by_format('sql')).to eq([])
      expect(described_class.find(1)).to be_nil
      expect(find_by_hash('a' * 32)).to be_nil
      expect(described_class.hash_exists?('a' * 32)).to be false
      expect(described_class.count).to eq(0)
      expect(described_class.cleanup!).to eq(0)
    end

    it 'refuses to store, and says how to create the table' do
      expect { store }.to raise_error(BetterStructureSql::SchemaVersionError, /table does not exist.*rails generate better_structure_sql:migration/m)
    end
  end

  describe '.cleanup!' do
    before { 4.times { |index| store("-- #{index}") } }

    it 'keeps the newest versions, counted from the given configuration, and returns how many it deleted' do
      kept = BetterStructureSql::SchemaVersion.order(:id).last(3).map(&:id)
      config.schema_versions_limit = 3

      expect(described_class.cleanup!(config:)).to eq(1)
      expect(BetterStructureSql::SchemaVersion.order(:id).ids).to eq(kept)
      expect(described_class.cleanup!(config:)).to eq(0)
    end

    # -1 is not valid, but only validate! says so: it must never delete everything
    it 'keeps every version when the limit is not positive' do
      [0, -1].each do |limit|
        config.schema_versions_limit = limit

        expect(described_class.cleanup!(config:)).to eq(0)
      end
      expect(described_class.count).to eq(4)
    end
  end

  describe '.calculate_hash' do
    it 'returns the MD5 of the content' do
      expect(described_class.calculate_hash("CREATE TABLE \"é\" ();\n")).to eq(Digest::MD5.hexdigest("CREATE TABLE \"é\" ();\n"))
      expect(described_class.calculate_hash('')).to eq('d41d8cd98f00b204e9800998ecf8427e')
    end

    it 'raises ArgumentError when content is nil' do
      expect { described_class.calculate_hash(nil) }.to raise_error(ArgumentError, 'Content cannot be nil')
    end
  end
end
