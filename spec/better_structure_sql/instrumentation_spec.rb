# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

RSpec.describe BetterStructureSql::Instrumentation do
  let(:connection) { ActiveRecord::Base.connection }
  let(:temp_dir)   { Pathname.new(Dir.mktmpdir) }
  let(:config)     { BetterStructureSql::Configuration.new.tap { |c| c.output_path = temp_dir.join('structure.sql') } }

  after { FileUtils.rm_rf(temp_dir) }

  def payloads(event, &)
    [].tap do |captured|
      ActiveSupport::Notifications.subscribed(->(notification) { captured << notification.payload }, event, &)
    end
  end

  it 'returns the result of the block' do
    expect(described_class.instrument(:dump, {}) { 'SQL' }).to eq('SQL')
  end

  describe 'dump.better_structure_sql' do
    it 'describes a single-file dump' do
      content = nil
      payload = payloads('dump.better_structure_sql') { content = BetterStructureSql::Dumper.new(config, connection).dump }.sole

      expect(payload).to include(output_path: config.output_path, layout: :single_file, file_count: 1)
      expect(payload[:objects][:tables]).to eq(content.scan(/^CREATE TABLE/).size)
      expect(payload[:objects]).to include(indexes: be_positive)
    end

    it 'describes a multi-file dump by its layout' do
      config.output_path = temp_dir.join('schema')
      config.file_layout = :per_object
      files = nil
      payload = payloads('dump.better_structure_sql') { files = BetterStructureSql::Dumper.new(config, connection).dump }.sole

      expect(payload).to include(output_path: config.output_path, layout: :per_object, file_count: files.size)
      expect(payload[:objects]).to include(tables: be_positive)
    end

    it 'reports a failed dump and lets the error propagate' do
      allow(BetterStructureSql::SectionBuilder).to receive(:new).and_raise(BetterStructureSql::IntrospectionError, 'no privileges')
      payload = payloads('dump.better_structure_sql') do
        expect { BetterStructureSql::Dumper.new(config, connection).dump }.to raise_error(BetterStructureSql::IntrospectionError)
      end.sole

      expect(payload).to include(output_path: config.output_path, exception: ['BetterStructureSql::IntrospectionError', 'no privileges'])
    end
  end

  describe 'load.better_structure_sql' do
    it 'describes the loaded files' do
      FileUtils.mkdir_p(temp_dir.join('schema/05_tables'))
      temp_dir.join('schema/05_tables/000001.sql').write("CREATE TABLE loaded_a (id integer);\n\nCREATE TABLE loaded_b (id integer);\n")
      temp_dir.join('schema/05_tables/000002.sql').write("CREATE TABLE loaded_c (id integer);\n")
      payload = payloads('load.better_structure_sql') { BetterStructureSql::SchemaLoader.new(config).load(temp_dir.join('schema')) }.sole

      expect(payload).to eq(path: temp_dir.join('schema').to_s, file_count: 2, statement_count: 3)
    end
  end

  describe 'store.better_structure_sql' do
    it 'tells a stored version from an unchanged schema' do
      File.write(config.output_path, "SELECT 1;\n")
      stored, skipped = payloads('store.better_structure_sql') do
        2.times { BetterStructureSql::SchemaVersions.store_current(connection, config:) }
      end

      version = BetterStructureSql::SchemaVersion.sole
      expect(stored).to eq(output_path: config.output_path, stored: true, version_id: version.id, content_hash: version.content_hash)
      expect(skipped).to eq(stored.merge(stored: false))
    end
  end
end
