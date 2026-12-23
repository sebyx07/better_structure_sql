# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

# Metadata: schema_version_metadata_spec.rb. Validations: spec/integration/schema_version_validations_spec.rb.
RSpec.describe BetterStructureSql::SchemaVersion do
  it 'returns the content in UTF-8, also over a connection with encoding: latin1' do
    content = "COMMENT ON TABLE a IS 'größe';"
    returned = described_class.type_for_attribute('content').deserialize(content.encode(Encoding::ISO_8859_1))

    expect(returned).to eq(content)
    expect(returned.encoding).to eq(Encoding::UTF_8)
  end

  it 'takes the bytes of a PostgreSQL database with SQL_ASCII for UTF-8' do
    expect(described_class.type_for_attribute('content').deserialize('größe'.b)).to eq('größe')
  end

  describe 'scopes' do
    let!(:old)    { create(:schema_version, format_type: 'rb', created_at: Time.utc(2026, 1, 1)) }
    let!(:first)  { create(:schema_version, :multi_file, created_at: Time.utc(2026, 1, 2)) }
    let!(:second) { create(:schema_version, created_at: Time.utc(2026, 1, 2)) }

    it 'orders by age, and by insertion when timestamps tie' do
      expect(described_class.latest_first).to eq([second, first, old])
      expect(described_class.oldest_first).to eq([old, first, second])
      expect(described_class.recent(2)).to eq([second, first])
      expect(described_class.latest).to eq(second)
    end

    it 'filters by format and output mode' do
      expect(described_class.by_format('rb')).to eq([old])
      expect(described_class.by_output_mode('multi_file')).to eq([first])
    end
  end

  describe '#extract_zip_to_directory' do
    around { |example| Dir.mktmpdir { |directory| @directory = directory and example.run } }

    it 'writes the files of the archive and returns the directory' do
      archive = BetterStructureSql::ZipGenerator.create_from_file_map('05_tables/000001.sql' => 'CREATE TABLE a ();')
      version = create(:schema_version, :multi_file, zip_archive: archive).reload

      expect(version.extract_zip_to_directory(@directory)).to eq(@directory)
      expect(File.read(File.join(@directory, '05_tables/000001.sql'))).to eq('CREATE TABLE a ();')
    end

    it 'returns nil without an archive' do
      expect(build(:schema_version).extract_zip_to_directory(@directory)).to be_nil
    end
  end
end
