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

  # MySQL's TEXT and BLOB hold 64 KB. PostgreSQL ignores the limit, and no suite runs on MySQL.
  it 'gives the large columns a limit that MySQL maps to LONGTEXT and LONGBLOB' do
    expect(generated_migration).to include('t.text :content, limit: 16.megabytes, null: false')
      .and include('t.binary :zip_archive, limit: 16.megabytes, null: true')
      .and include("ActiveRecord::Migration[#{ActiveRecord::VERSION::MAJOR}.#{ActiveRecord::VERSION::MINOR}]")
  end
end
