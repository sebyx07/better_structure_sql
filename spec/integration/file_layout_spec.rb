# frozen_string_literal: true

require 'rails_helper'
require_relative '../support/postgresql_catalog'

# Connects to the database the dump is made from; ActiveRecord::Base loads it in another role
class FileLayoutSourceRecord < ActiveRecord::Base
  self.abstract_class = true
end

RSpec.describe 'One file per object' do
  let(:temp_dir) { Pathname.new(Dir.mktmpdir) }

  after { FileUtils.rm_rf(temp_dir) }

  # Dumps to a directory of its own and returns its files
  # @return [Hash<String, String>] Relative path => bytes
  def dump_files(connection, directory, file_layout: :per_object, **options)
    config = BetterStructureSql::Configuration.new
    config.output_path = temp_dir.join(directory)
    { file_layout:, **options }.each { |option, value| config.public_send(:"#{option}=", value) }
    BetterStructureSql::Dumper.new(config, connection).dump(store_version: false)

    temp_dir.join(directory).glob('**/*').select(&:file?).to_h do |path|
      [path.relative_path_from(temp_dir.join(directory)).to_s, path.binread]
    end
  end

  describe 'changes to a schema' do
    let(:connection) { ActiveRecord::Base.connection }

    before do
      20.times { |index| create_table(format('bss_layout_%02d', index)) }
    end

    def create_table(name)
      connection.execute("CREATE TABLE #{name} (id bigint, code varchar(10))")
      connection.execute("CREATE INDEX index_#{name}_on_code ON #{name} (code)")
    end

    # Files that differ between the dumps before and after a change, added and removed ones included
    def changed_files(**)
      before = dump_files(connection, 'schema', **)
      yield
      after = dump_files(connection, 'schema', **)
      (before.keys | after.keys).reject { |path| before[path] == after[path] }
    end

    it 'touch only the files of the object that changed' do
      expect(changed_files { create_table('bss_layout_00_first') })
        .to contain_exactly('05_tables/bss_layout_00_first.sql', '06_indexes/bss_layout_00_first.sql')
      expect(changed_files { connection.execute('ALTER TABLE bss_layout_05 ADD COLUMN note text') })
        .to contain_exactly('05_tables/bss_layout_05.sql')
      expect(changed_files { connection.execute('DROP TABLE bss_layout_00_first') })
        .to contain_exactly('05_tables/bss_layout_00_first.sql', '06_indexes/bss_layout_00_first.sql')
    end

    it 'shift the objects of every later file in the chunked layout' do
      changed = changed_files(file_layout: :chunked, max_lines_per_file: 3) { create_table('bss_layout_00_first') }

      expect(changed.grep(%r{\A05_tables/}).size).to be > 5
      expect(changed).to include('_manifest.json')
    end
  end

  describe 'round trip on PostgreSQL' do
    before(:all) do
      skip 'requires a PostgreSQL DATABASE_URL' unless ActiveRecord::Base.connection.adapter_name.match?(/postg/i)

      base_config = ActiveRecord::Base.connection_db_config.configuration_hash
      @database_names = %w[source target].map { |role| "#{base_config[:database]}_file_layout_#{role}" }
      PostgresqlCatalog.create_fixture_database(base_config, @database_names.first)
      ActiveRecord::Base.connection.drop_database(@database_names.last)
      ActiveRecord::Base.connection.create_database(@database_names.last)
      FileLayoutSourceRecord.establish_connection(base_config.merge(database: @database_names.first))
      with_target { ActiveRecord::Base.establish_connection(base_config.merge(database: @database_names.last)) }
      source = FileLayoutSourceRecord.connection
      source.execute(<<~SQL)
        CREATE TABLE "layout_CASE" (id bigint);
        CREATE TABLE "layout_case" (id bigint);
        CREATE TABLE "layout/../../slash" (id bigint);
        CREATE TABLE con (id bigint);
        CREATE INDEX ON "layout_CASE" (id);
        CREATE INDEX ON con (id);
      SQL
    end

    after(:all) do
      next unless @database_names

      FileLayoutSourceRecord.remove_connection
      with_target { ActiveRecord::Base.remove_connection }
      @database_names.each { |database| ActiveRecord::Base.connection.drop_database(database) }
    end

    def with_target(&)
      ActiveRecord::Base.connected_to(role: :file_layout_target, &)
    end

    it 'loads into an empty database and dumps again identically' do
      source = FileLayoutSourceRecord.connection
      first_dump = dump_files(source, 'schema')

      with_target do
        BetterStructureSql::SchemaLoader.new.load(temp_dir.join('schema'))
        target = ActiveRecord::Base.connection

        expect(dump_files(target, 'reloaded')).to eq(first_dump)
        expect(PostgresqlCatalog.fingerprint(target)).to eq(PostgresqlCatalog.fingerprint(source))
      end
    end

    it 'holds the statements of the chunked layout' do
      source = FileLayoutSourceRecord.connection
      paragraphs = lambda do |files|
        files.except('_manifest.json').values.flat_map { |sql| sql.chomp.split("\n\n") }.sort
      end
      per_object = paragraphs.call(dump_files(source, 'per_object'))

      expect(per_object - [BetterStructureSql::FileWriter::GENERATED_COMMENT])
        .to eq(paragraphs.call(dump_files(source, 'chunked', file_layout: :chunked)))
    end

    it 'names files after tables and marks only the objects that need others' do
      files = dump_files(FileLayoutSourceRecord.connection, 'schema').keys

      expect(files).to include('05_tables/orders.sql', '05_tables/layout_case.sql', '06_indexes/con-1143da2b.sql')
      expect(files.grep(%r{\A05_tables/~})).to include('05_tables/~1-b_cars.sql', '05_tables/~2-a_sports_cars.sql')
      expect(files.grep(/layout_case|slash/).size).to eq(4)
    end
  end
end
