# frozen_string_literal: true

require 'rails_helper'
require 'open3'

# Why schema_migrations is sorted by time: two branches with a migration each usually conflict there. In these merges
# that is all git reports, and the tables it merged are not those of a database that ran both migrations.
RSpec.describe 'Merging the dumps of two branches with git' do
  let(:connection) { ActiveRecord::Base.connection }
  let(:temp_dir)   { Pathname.new(Dir.mktmpdir) }
  let(:repository) { temp_dir.join('repository') }

  before do
    skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i)
    others = connection.tables - ['schema_migrations']
    connection.execute("DROP TABLE #{others.map { |name| connection.quote_table_name(name) }.join(', ')}") if others.any?
    # So many that the conflict comes from their order, not from the short list
    versions = Array.new(10) { |index| "('202401080900#{index}#{index}')" }
    connection.execute("INSERT INTO schema_migrations (version) VALUES #{versions.join(', ')}")
  end

  after { FileUtils.rm_rf(temp_dir) }

  # @param migrations [Array<Array(String, Array<String>)>] Version and statements of each
  # @return [Hash<String, String>] Files of the dump
  def dump(migrations, settings)
    config = BetterStructureSql::Configuration.new
    { output_path: temp_dir.join('schema'), **settings }.each { |option, value| config.public_send(:"#{option}=", value) }
    connection.transaction(requires_new: true) do
      migrations.each do |version, statements|
        [*statements, "INSERT INTO schema_migrations (version) VALUES ('#{version}')"].each { |sql| connection.execute(sql) }
      end
      BetterStructureSql::Dumper.new(config, connection).dump(store_version: false)
      raise ActiveRecord::Rollback
    end
    File.file?(config.output_path) ? { 'structure.sql' => File.read(config.output_path) } : files_in(temp_dir.join('schema'))
  end

  def files_in(directory)
    Dir.glob('**/*', base: directory).select { |path| directory.join(path).file? }.index_with { |path| directory.join(path).read }
  end

  def git(*arguments)
    environment = { 'GIT_CONFIG_GLOBAL' => File::NULL, 'GIT_CONFIG_NOSYSTEM' => '1' }
    Open3.capture2e(environment, 'git', '-c', 'user.name=spec', '-c', 'user.email=spec@example.com', *arguments, chdir: repository.to_s)
  end

  def git!(*arguments)
    output, status = git(*arguments)
    raise output unless status.success?

    output
  end

  def commit(files)
    git!('rm', '-rqf', '--ignore-unmatch', '.')
    files.each { |path, content| repository.join(path).tap { |file| file.dirname.mkpath }.write(content) }
    git!('add', '-A')
    git!('commit', '-qm', 'dump')
  end

  # @return [Array(Hash<String, String>, Array<String>)] Files after the merge, and those in conflict
  def merge(base, ours, theirs)
    FileUtils.rm_rf(repository)
    repository.mkpath
    git!('init', '-q', '-b', 'ours')
    commit(base)
    git!('checkout', '-qb', 'theirs')
    commit(theirs)
    git!('checkout', '-q', 'ours')
    commit(ours)
    output, status = git('merge', '--no-edit', 'theirs')
    conflicts = git!('diff', '--name-only', '--diff-filter=U').split("\n")
    raise output unless status.success? || conflicts.any?

    [files_in(repository), conflicts]
  end

  # @return [Array(Hash, Array<String>, Hash)] Tables after the merge, files in conflict, tables of a database that ran both
  def merge_branches(ours, theirs, **settings)
    branches = [['20240611101502', ours], ['20240612154417', theirs]]
    base, *sides, both = [[], [branches[0]], [branches[1]], branches].map { |migrations| dump(migrations, settings) }
    merged, conflicts = merge(base, *sides)
    [tables(merged), conflicts, tables(both)]
  end

  # @return [Hash<String, Array<String>>] Table => columns
  def tables(files)
    files.values.join("\n").scan(/^CREATE TABLE IF NOT EXISTS "(\w+)" \((.*?)^\);/m).to_h { |name, body| [name, body.scan(/^  "(\w+)"/).flatten] }
  end

  def create_table(name, columns)
    connection.execute("CREATE TABLE #{name} (#{columns.join(' integer, ')} integer)")
  end

  # The lines of products are those of payments, so git takes the new names of three tables for the change
  it 'can put a column of a renamed table into the next one of a single file' do
    %w[orders payments products].each { |name| create_table(name, %w[id name status]) }

    merged, conflicts, both = merge_branches(['ALTER TABLE payments ADD COLUMN total integer'], ['ALTER TABLE payments RENAME TO purchases'],
                                             output_path: temp_dir.join('structure.sql'))

    expect(both.slice('products', 'purchases')).to eq('products' => %w[id name status], 'purchases' => %w[id name status total])
    expect(merged.slice('products', 'purchases')).to eq('products' => %w[id name status total], 'purchases' => %w[id name status])
    expect(conflicts).to eq(['structure.sql'])
  end

  # Ours moves the table m to the second file, theirs deletes it from the first one: git does both
  it 'can bring a dropped table back in the chunked layout' do
    { a: 40, b: 12, m: 36, n: 60 }.each { |name, size| create_table(name, Array.new(size) { |index| "column#{index}" }) }
    grow = Array.new(22) { |index| "ALTER TABLE a ADD COLUMN added#{index} integer" }

    merged, conflicts, both = merge_branches(grow, ['DROP TABLE m'], file_layout: :chunked, max_lines_per_file: 100)

    expect([both, merged].map { |tables| tables.key?('m') }).to eq([false, true])
    expect(conflicts).to eq(['20_migrations/000001.sql'])
  end

  # Git takes coupons.sql for the new name of carts.sql, and applies the change of the other branch there
  it 'can put a column of a dropped table into a similar new one with one file per object' do
    create_table('carts', %w[id name status note])

    merged, conflicts, both = merge_branches(['ALTER TABLE carts ADD COLUMN locked integer'],
                                             ['DROP TABLE carts', 'CREATE TABLE coupons (id integer, code integer, status integer, note integer)'], file_layout: :per_object)

    expect(both['coupons']).to eq(%w[id code status note])
    expect(merged['coupons']).to eq(%w[id code status note locked])
    expect(conflicts).to eq(['20_migrations/schema_migrations.sql'])
  end
end
