# frozen_string_literal: true

require 'rails_helper'

# A small catalog fixture that does not require SQL-standard function bodies.
class TriggerModeSourceRecord < ActiveRecord::Base
  self.abstract_class = true
end

RSpec.describe 'PostgreSQL trigger firing mode round-trip' do
  let(:temp_dir) { Dir.mktmpdir }
  let(:config)   { BetterStructureSql::Configuration.new }
  let(:mode_sql) do
    <<~SQL
      SELECT c.relname, t.tgname, t.tgenabled
      FROM pg_trigger t
      JOIN pg_class c ON c.oid = t.tgrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public' AND t.tgname IN ('capture_event', 'capture_ordinary')
      ORDER BY c.relname, t.tgname
    SQL
  end

  before(:all) do
    skip 'requires a PostgreSQL DATABASE_URL' unless ActiveRecord::Base.connection.adapter_name.match?(/postg/i)

    base = ActiveRecord::Base.connection_db_config.configuration_hash
    @database_names = %w[source target].map { |role| "#{base[:database]}_trigger_#{role}" }
    @database_names.each do |database|
      ActiveRecord::Base.connection.drop_database(database)
      ActiveRecord::Base.connection.create_database(database)
    end
    TriggerModeSourceRecord.establish_connection(base.merge(database: @database_names.first))
    with_target { ActiveRecord::Base.establish_connection(base.merge(database: @database_names.last)) }
    TriggerModeSourceRecord.connection.execute(File.read(File.expand_path('../fixtures/postgresql_trigger_modes.sql', __dir__)))
  end

  after(:all) do
    next unless @database_names

    TriggerModeSourceRecord.remove_connection
    with_target { ActiveRecord::Base.remove_connection }
    @database_names.each { |database| ActiveRecord::Base.connection.drop_database(database) }
  end

  before do
    with_target { ActiveRecord::Base.connection.execute('DROP SCHEMA public CASCADE; CREATE SCHEMA public;') }
  end

  after { FileUtils.rm_rf(temp_dir) }

  def with_target(&)
    ActiveRecord::Base.connected_to(role: :trigger_mode_target, &)
  end

  def dump(connection)
    BetterStructureSql::Dumper.new(config, connection).dump(store_version: false)
    paths = File.directory?(config.output_path) ? Dir.glob('**/*', base: config.output_path) : [File.basename(config.output_path)]
    root = File.directory?(config.output_path) ? config.output_path : File.dirname(config.output_path)
    paths.select { |relative| File.file?(File.join(root, relative)) }
         .sort.index_with { |relative| File.binread(File.join(root, relative)) }
  end

  { 'single-file' => 'structure.sql', 'multi-file' => 'schema' }.each do |mode, path|
    it "preserves all root and partition firing modes in a #{mode} dump" do
      source = TriggerModeSourceRecord.connection
      config.output_path = File.join(temp_dir, path)
      config.max_lines_per_file = 5
      trigger_names = BetterStructureSql::Adapters::Registry.adapter_for(source).fetch_triggers(source).pluck(:name).uniq.sort
      expect(trigger_names).to eq(%w[capture_event capture_ordinary])
      first_dump = dump(source)

      with_target do
        BetterStructureSql::SchemaLoader.new(config).load
        target = ActiveRecord::Base.connection
        expect(target.select_rows(mode_sql)).to eq(source.select_rows(mode_sql))
        expect(target.select_rows(mode_sql)).to include(%w[events_same capture_event A], %w[a_events_nested capture_event A])
        expect(dump(target)).to eq(first_dump)
      end
    end
  end
end
