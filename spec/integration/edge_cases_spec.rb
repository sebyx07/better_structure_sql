# frozen_string_literal: true

require 'rails_helper'

# Names that only work when every statement quotes them, and names at the length limit.
# DDL is transactional on PostgreSQL and SQLite, so each example works on the suite's
# database and DatabaseCleaner brings the original tables back.
RSpec.describe 'Edge cases round trip' do
  let(:connection) { ActiveRecord::Base.connection }
  let(:temp_dir)   { Dir.mktmpdir }
  let(:config)     { BetterStructureSql::Configuration.new.tap { |c| c.output_path = File.join(temp_dir, 'structure.sql') } }

  before { empty_database }

  after { FileUtils.rm_rf(temp_dir) }

  def postgresql? = connection.adapter_name.match?(/postg/i)

  def empty_database
    if postgresql?
      connection.execute('DROP SCHEMA public CASCADE; CREATE SCHEMA public')
    else
      connection.views.each { |view| connection.execute("DROP VIEW #{connection.quote_table_name(view)}") }
      # Children first: a table that is referenced cannot be dropped
      connection.tables.partition { |table| connection.foreign_keys(table).any? }.flatten.each { |table| connection.drop_table(table) }
    end
  end

  def dump
    BetterStructureSql::Dumper.new(config, connection).dump(store_version: false)
    File.read(config.output_path)
  end

  # Dumps, loads the dump into the emptied database and dumps again
  #
  # @return [String] the dump
  def round_trip
    first_dump = dump
    empty_database
    BetterStructureSql::SchemaLoader.new(config).load
    expect(dump).to eq(first_dump)
    first_dump
  end

  # SQL, because ActiveRecord reads quotes and dots in the name of a table as a schema
  def create_objects(parent, child, column)
    index, view = ["#{column.first(40)}_idx", "#{child.first(40)}_view"].map { |name| connection.quote_column_name(name) }
    parent, child, column = [parent, child, column].map { |name| connection.quote_column_name(name) }
    connection.execute("CREATE TABLE #{parent} (id bigint PRIMARY KEY, #{column} text NOT NULL)")
    connection.execute("CREATE TABLE #{child} (id bigint PRIMARY KEY, parent_id bigint REFERENCES #{parent} (id))")
    connection.execute("CREATE UNIQUE INDEX #{index} ON #{parent} (#{column})")
    connection.execute("CREATE VIEW #{view} AS SELECT #{column} FROM #{parent}")
  end

  it 'round-trips a database without objects' do
    expect(round_trip).not_to include('CREATE TABLE')
  end

  it 'round-trips reserved words' do
    create_objects('select', 'order', 'group')

    round_trip
    expect(connection.tables).to contain_exactly('select', 'order')
    expect(connection.columns('select').map(&:name)).to eq(%w[id group])
    expect(connection.foreign_keys('order').map(&:to_table)).to eq(['select'])
    expect(connection.views).to eq(['order_view'])
  end

  it 'round-trips Unicode, spaces and quotes' do
    create_objects('größe 📏', '注文 "neu"', "l'öffnung")

    round_trip
    expect(connection.tables).to contain_exactly('größe 📏', '注文 "neu"')
    expect(connection.columns('größe 📏').map(&:name)).to eq(['id', "l'öffnung"])
    expect(connection.indexes('größe 📏').map(&:columns)).to eq([["l'öffnung"]])
    expect(connection.views).to eq(['注文 "neu"_view'])
  end

  # PostgreSQL cuts a name after 63 bytes, so names that differ only behind that would be one
  it 'round-trips names of 63 bytes' do
    parent = "#{'p' * 61}ß"
    child = 'c' * 63
    column = 'x' * 63
    create_objects(parent, child, column)

    round_trip
    expect(connection.tables).to contain_exactly(parent, child)
    expect(connection.columns(parent).map(&:name)).to eq(['id', column])
    expect(connection.foreign_keys(child).map(&:to_table)).to eq([parent])
  end
end
