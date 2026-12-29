# frozen_string_literal: true

require 'rails_helper'
require 'rails/generators'
require 'tmpdir'
require 'generators/better_structure_sql/migration_generator'

RSpec.describe BetterStructureSql::Generators::MigrationGenerator do
  let(:temp_dir)   { Dir.mktmpdir }
  let(:connection) { ActiveRecord::Base.connection }
  let(:table)      { BetterStructureSql::SchemaVersion.table_name }

  around do |example|
    verbose = ActiveRecord::Migration.verbose
    ActiveRecord::Migration.verbose = false
    example.run
  ensure
    ActiveRecord::Migration.verbose = verbose
    BetterStructureSql::SchemaVersion.reset_column_information
    connection.clear_cache! # Statements prepared for a table with other columns
    FileUtils.rm_rf(temp_dir)
  end

  def generated_migration
    described_class.start([], destination_root: temp_dir, quiet: true)
    File.read(Dir.glob(File.join(temp_dir, 'db/migrate/*_create_better_structure_sql_schema_versions.rb')).sole)
  end

  # In the transaction DatabaseCleaner rolls back, so the table of the suite returns
  it 'creates a table that stores versions, and drops it again' do
    namespace = Module.new
    namespace.module_eval(generated_migration)
    migration = namespace::CreateBetterStructureSqlSchemaVersions.new
    connection.drop_table(table)

    migration.exec_migration(connection, :up)
    BetterStructureSql::SchemaVersion.reset_column_information
    version = create(:schema_version, :multi_file)

    expect(version.reload).to have_attributes(content_size: version.content.bytesize, output_mode: 'multi_file')
    expect(connection.indexes(table).map(&:columns)).to contain_exactly(['created_at'], ['content_hash'], ['output_mode'])
    expect(connection.check_constraints(table).map(&:name)).to contain_exactly('format_type_check', 'output_mode_check')

    migration.exec_migration(connection, :down)
    expect(connection.table_exists?(table)).to be false
  end

  it 'writes the migration to the directory where the application keeps its migrations, and finds it there on rails destroy' do
    allow(Rails.application.config).to receive(:paths).and_return('db/migrate' => ['database/migrations'])
    files = -> { Dir.children(File.join(temp_dir, 'database/migrations')) }
    described_class.start([], destination_root: temp_dir, quiet: true)
    name = files.call.sole
    path = File.join(temp_dir, 'database/migrations', name)

    expect(name).to end_with('_create_better_structure_sql_schema_versions.rb')

    File.write(path, "# edited\n")
    described_class.start([], destination_root: temp_dir, quiet: true, behavior: :revoke)
    expect(files.call).to eq([name])

    File.delete(path)
    described_class.start([], destination_root: temp_dir, quiet: true)
    described_class.start([], destination_root: temp_dir, quiet: true, behavior: :revoke)
    expect(files.call).to be_empty
  end

  # In the same transaction. Version 0.1.0 of the gem is the only one with another set of columns
  describe 'with a table that version 0.1.0 created' do
    let!(:version) { create(:schema_version) }
    let(:versions)    { BetterStructureSql::SchemaVersions }
    let(:temp_config) { BetterStructureSql::Configuration.new.tap { |config| config.output_path = File.join(temp_dir, 'structure.sql') } }

    before do
      File.write(temp_config.output_path, version.content)
      connection.remove_column(table, :content_hash)
      BetterStructureSql::SchemaVersion.reset_column_information
    end

    it 'refuses to read, store or clean up versions, and names the migration to run' do
      [
        -> { versions.latest }, -> { versions.find(version.id) }, -> { versions.latest_hash }, -> { versions.cleanup! },
        -> { versions.store_current(connection, config: temp_config) },
        -> { versions.store(content: '-- a', content_hash: 'a' * 32, format_type: 'sql', pg_version: '17.0') }
      ].each do |work|
        expect(&work).to raise_error(BetterStructureSql::SchemaVersionError, /no column content_hash.*add_column :#{table}, :content_hash/m)
      end
    end

    it 'reads its versions after that migration, and recognizes the schema they hold' do
      migration = begin
        versions.count
      rescue BetterStructureSql::SchemaVersionError => e
        e.message.lines.drop(1).join
      end
      ActiveRecord::Migration[7.1].new.instance_eval(migration)

      expect(versions.latest).to have_attributes(id: version.id, content_hash: version.content_hash)
      expect(versions.store_current(connection, config: temp_config)).to be_skipped
      expect(connection.columns(table).find { |column| column.name == 'content_hash' }.null).to be false
    end
  end

  # MySQL's TEXT and BLOB hold 64 KB. PostgreSQL ignores the limit, and no suite runs on MySQL.
  it 'gives the large columns a limit that MySQL maps to LONGTEXT and LONGBLOB' do
    expect(generated_migration).to include('t.text :content, limit: 16.megabytes, null: false')
      .and include('t.binary :zip_archive, limit: 16.megabytes, null: true')
      .and include("ActiveRecord::Migration[#{ActiveRecord::VERSION::MAJOR}.#{ActiveRecord::VERSION::MINOR}]")
  end
end
