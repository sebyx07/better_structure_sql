# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

RSpec.describe BetterStructureSql::Dumper do
  let(:connection) { ActiveRecord::Base.connection }
  let(:temp_dir)   { Pathname.new(Dir.mktmpdir) }
  let(:config) do
    BetterStructureSql::Configuration.new.tap do |c|
      c.output_path = temp_dir.join('structure.sql')
      c.enable_schema_versions = true
    end
  end
  let(:dumper) { described_class.new(config, connection) }

  after { FileUtils.rm_rf(temp_dir) }

  # PostgreSQL makes the INSERT idempotent; SQLite loads into a purged database
  def migrations_insert_suffix
    connection.adapter_name.match?(/postg/i) ? 'ON CONFLICT DO NOTHING;' : ';'
  end

  # Versions in schema_migrations after executing a single-file SQLite dump in an empty database
  def loaded_migration_versions(path)
    database = SQLite3::Database.new(':memory:')
    database.execute_batch(File.read(path))
    database.execute('SELECT version FROM schema_migrations ORDER BY version').flatten
  ensure
    database&.close
  end

  def record_schema_migrations(versions)
    connection.execute('DELETE FROM schema_migrations')
    versions.each { |v| connection.execute("INSERT INTO schema_migrations (version) VALUES ('#{v}')") }
  end

  # On MySQL the header depends on the tables, which a session reads once
  it 'asks for everything that comes from the database in one session, for a file and for a directory' do
    calls = []
    adapter = BetterStructureSql::Adapters::Registry.adapter_for(connection)
    allow(BetterStructureSql::Adapters::Registry).to receive(:adapter_for).and_return(adapter)
    allow(adapter).to(receive(:with_dump_session).and_wrap_original { |session, *arguments, &block| session.call(*arguments, &block).tap { calls << :end } })
    %i[fetch_tables dump_header search_path_statement].each do |name|
      allow(adapter).to(receive(name).and_wrap_original { |method, *arguments| method.call(*arguments).tap { calls << name } })
    end

    %w[structure.sql schema].each do |path|
      config.output_path = temp_dir.join(path)
      dumper.dump(store_version: false)
    end

    expect(calls).to eq(%i[fetch_tables dump_header search_path_statement end] * 2)
  end

  describe 'storing a schema version' do
    it 'stores the single-file dump with its content hash' do
      output = dumper.dump(store_version: true)

      version = BetterStructureSql::SchemaVersion.latest
      expect(version.content).to eq(output)
      expect(version.content_hash).to eq(Digest::MD5.hexdigest(output))
      expect(version.output_mode).to eq('single_file')
    end

    it 'stores when versioning is enabled and no explicit choice is made' do
      expect { dumper.dump }.to change(BetterStructureSql::SchemaVersion, :count).by(1)
    end

    it 'does not store an unchanged schema twice' do
      dumper.dump(store_version: true)

      expect { dumper.dump(store_version: true) }.not_to change(BetterStructureSql::SchemaVersion, :count)
    end

    it 'does not store when versioning is disabled' do
      config.enable_schema_versions = false

      expect { dumper.dump(store_version: true) }.not_to change(BetterStructureSql::SchemaVersion, :count)
    end

    it 'raises instead of hiding a storage failure' do
      allow(BetterStructureSql::SchemaVersions).to receive(:store_current)
        .and_raise(BetterStructureSql::Error, 'Schema versions table does not exist')

      expect { dumper.dump(store_version: true) }.to raise_error(BetterStructureSql::Error, /does not exist/)
    end

    context 'with multi-file output' do
      before { config.output_path = temp_dir.join('schema') }

      it 'stores a ZIP of the dumped directory and keeps the directory' do
        file_map = dumper.dump(store_version: true)

        version = BetterStructureSql::SchemaVersion.latest
        expect(version.output_mode).to eq('multi_file')
        expect(version.zip_archive).to be_present
        expect(version.content).to include('COMMENT ON').or include('CREATE TABLE')
        expect(file_map.keys).to all(satisfy { |path| temp_dir.join('schema', path).file? })
      end
    end
  end

  describe 'a Ruby schema as output_path' do
    it 'refuses to overwrite the file Rails writes' do
      schema = temp_dir.join('schema.rb')
      schema.write('ActiveRecord::Schema')
      config.output_path = schema

      expect { dumper.dump(store_version: false) }.to raise_error(BetterStructureSql::ConfigurationError, /schema\.rb, a Ruby schema that Rails writes/)
      expect(schema.read).to eq('ActiveRecord::Schema')
    end
  end

  describe 'objects the dump leaves out' do
    let(:logger) { instance_spy(ActiveSupport::Logger) }

    before do
      config.enable_schema_versions = false
      allow(Rails).to receive(:logger).and_return(logger)
    end

    it 'are named in one warning, without those that belong to the server' do
      undumped = %w[publication grants publication operator].map { |type| { type:, name: 'x', reason: 'not dumped' } }
      allow(dumper.adapter).to receive(:fetch_undumped_objects).and_return(undumped)

      dumper.dump

      expect(logger).to have_received(:warn)
        .with('[BetterStructureSql] The dump leaves out: publication (2), operator (1). Details: rails db:schema:doctor').once
    end

    it 'cause no warning when there are none' do
      dumper.dump

      expect(logger).not_to have_received(:warn)
    end
  end

  describe 'the end of a file' do
    before { config.enable_schema_versions = false }

    it 'is one newline in a single-file dump, which returns exactly what it writes' do
      output = dumper.dump

      expect(output).to match(/\S\n\z/)
      expect(File.binread(config.output_path)).to eq(output.b)
    end

    it 'is one newline in every file of a directory' do
      config.output_path = temp_dir.join('schema')

      dumper.dump

      contents = temp_dir.join('schema').glob('**/*').select(&:file?).map(&:binread)
      expect(contents.reject(&:empty?)).to all(match(/\S\n\z/n))
    end
  end

  it 'parts the sections of a single file as add_section_spacing says' do
    spaced = dumper.dump(store_version: false)
    config.add_section_spacing = false

    expect(spaced).to match(/\A\S.*^-- Tables\n\n/m)
    expect(dumper.dump(store_version: false)).to eq(spaced.gsub(/\n\n(?=-- \w+\n)/, "\n"))
  end

  describe 'multi-file output' do
    before do
      config.output_path = temp_dir.join('schema')
      config.enable_schema_versions = false
    end

    it 'removes a manifest left by an earlier dump when manifests are disabled' do
      dumper.dump
      config.generate_manifest = false

      dumper.dump

      expect(temp_dir.join('schema', '_manifest.json')).not_to exist
    end

    it 'removes files of objects that were dropped since the last dump' do
      connection.execute('CREATE VIEW bss_stale_view AS SELECT 1 AS one')
      dumper.dump
      connection.execute('DROP VIEW bss_stale_view')

      dumper.dump

      expect(temp_dir.join('schema', '08_views')).not_to exist
    end

    it 'has a manifest that no change of the schema changes, so that branches never conflict in it' do
      manifests = %i[chunked per_object].to_h do |layout|
        config.file_layout = layout
        dumper.dump
        [layout, temp_dir.join('schema/_manifest.json').read]
      end

      expect(manifests).to eq(%i[chunked per_object].index_with { |layout| "{\n  \"version\": \"1.0\",\n  \"file_layout\": \"#{layout}\"\n}\n" })
    end
  end

  describe 'relation-dependent objects' do
    before do
      skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i)
      config.enable_schema_versions = false
      connection.execute(<<~SQL)
        CREATE VIEW bss_view AS SELECT 1 AS one;
        CREATE MATERIALIZED VIEW bss_matview AS SELECT 2 AS two;
        CREATE FUNCTION bss_plain() RETURNS integer LANGUAGE sql AS $$ SELECT 1 $$;
      SQL
    end

    it 'keeps the fixed functions, views, materialized views layout when nothing crosses sections' do
      titles = dumper.dump.lines.grep(/^-- /).map(&:strip)

      expect(titles.count('-- Functions')).to eq(1)
      expect(titles.index('-- Functions')).to be < titles.index('-- Tables')
      expect(titles.each_cons(2)).to include(['-- Views', '-- Materialized Views'])
    end

    it 'moves a function that needs a view behind that view' do
      connection.execute('CREATE FUNCTION bss_rows() RETURNS SETOF bss_view LANGUAGE sql AS $$ SELECT * FROM bss_view $$')

      output = dumper.dump

      expect(output.index('"bss_view"')).to be < output.index('FUNCTION public.bss_rows')
      expect(output.index('FUNCTION public.bss_plain')).to be < output.index('-- Tables')
    end

    it 'honours the include toggles' do
      connection.execute('CREATE FUNCTION bss_rows() RETURNS SETOF bss_view LANGUAGE sql AS $$ SELECT * FROM bss_view $$')
      config.include_views = false
      config.include_functions = false

      output = dumper.dump

      expect(output).to include('bss_matview')
      expect(%w[bss_view bss_rows bss_plain].select { |name| output.include?(name) }).to be_empty
    end

    it 'writes them in dependency order into the views directory in multi-file mode' do
      connection.execute('CREATE FUNCTION bss_rows() RETURNS SETOF bss_view LANGUAGE sql AS $$ SELECT * FROM bss_view $$')
      config.output_path = temp_dir.join('schema')

      file_map = dumper.dump

      views = file_map.fetch('08_views/000001.sql')
      expect(views.index('"bss_view"')).to be < views.index('FUNCTION public.bss_rows')
      expect(file_map.fetch('03_functions/000001.sql')).to include('bss_plain').and(satisfy { |sql| sql.exclude?('bss_rows') })
    end
  end

  describe 'schema migrations' do
    before { config.enable_schema_versions = false }

    it 'emits one INSERT, sorted by time' do
      record_schema_migrations(%w[20240105170241 20240101093012 20240102110533 3 12])

      expect(dumper.dump).to end_with(<<~SQL)
        -- Schema Migrations
        INSERT INTO "schema_migrations" (version) VALUES
        ('12'),
        ('20240101093012'),
        ('20240102110533'),
        ('20240105170241'),
        ('3')
        #{migrations_insert_suffix}
      SQL
    end

    it 'dumps the schema_migrations table the INSERT needs' do
      expect(dumper.dump).to match(/^CREATE TABLE (IF NOT EXISTS )?"schema_migrations" \(/)
    end

    it 'leaves no migration pending after the dump is loaded into an empty database' do
      skip 'loads into a second in-memory database; needs the SQLite default' unless connection.adapter_name.match?(/sqlite/i)
      record_schema_migrations(%w[20240101000000 20240102000000])
      dumper.dump

      versions = loaded_migration_versions(config.output_path)

      expect(versions).to eq(%w[20240101000000 20240102000000])
    end

    # In several files, a version in one of them would move one from each file to the next
    it 'keeps a list longer than max_lines_per_file in one file' do
      record_schema_migrations(Array.new(25) { |i| format('202401%08d', i) })
      config.output_path = temp_dir.join('schema')
      config.max_lines_per_file = 13

      files = { chunked: '000001.sql', per_object: 'schema_migrations.sql' }.map do |layout, name|
        config.file_layout = layout
        dumper.dump.select { |path, _| path.start_with?('20_migrations/') }.tap { |list| expect(list.keys).to eq(["20_migrations/#{name}"]) }
      end

      expect(files.flat_map(&:values)).to all(satisfy { |sql| sql.scan(/\('\d+'\)/).size == 25 && sql.scan('INSERT').one? })
      expect(temp_dir.join('schema/20_migrations').children.map { |file| file.basename.to_s }).to eq(['schema_migrations.sql'])
    end

    it 'has no section for an empty table' do
      record_schema_migrations([])

      expect(dumper.dump).not_to include('INSERT')
    end

    it 'escapes quotes in version values' do
      record_schema_migrations(['2024'])
      connection.execute("INSERT INTO schema_migrations (version) VALUES ('it''s')")

      expect(dumper.dump).to include("('it''s')")
    end
  end
end
