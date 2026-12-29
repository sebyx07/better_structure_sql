# frozen_string_literal: true

require 'rails_helper'
require_relative '../support/postgresql_catalog'

class BystanderRecord < ActiveRecord::Base
  self.abstract_class = true
end

# A dump describes the objects it contains. What it leaves out must not change a byte of it: other schemas, foreign
# tables, members of extensions, publications, and the temporary tables of any session that happens to be open.
RSpec.describe 'PostgreSQL dump next to objects it does not contain' do
  let(:connection) { BystanderRecord.connection }

  before(:all) do
    skip 'requires a PostgreSQL DATABASE_URL' unless ActiveRecord::Base.connection.adapter_name.match?(/postg/i)

    @base_config = ActiveRecord::Base.connection_db_config.configuration_hash
    @database = "#{@base_config[:database]}_bystanders"
  end

  before do
    PostgresqlCatalog.create_fixture_database(@base_config, @database)
    BystanderRecord.establish_connection(@base_config.merge(database: @database))
  end

  after do
    # Seconds for 1,600 temporary relations. DROP DATABASE waits only five for a session that removes them while it ends
    connection.execute('DISCARD TEMP')
  ensure
    BystanderRecord.remove_connection
    PreparedDatabase.drop(@base_config, @database)
  end

  def dump(options = {})
    Dir.mktmpdir do |directory|
      config = BetterStructureSql::Configuration.new
      options.each { |option, value| config.public_send(:"#{option}=", value) }
      config.output_path = File.join(directory, 'structure.sql')
      BetterStructureSql::Dumper.new(config, connection).dump(store_version: false).lines
    end
  end

  # The functions that print a definition look at the present catalog, not at the snapshot of the dump
  #
  # @yieldparam other [ActiveRecord::ConnectionAdapters::AbstractAdapter] Another session, once the dump has its snapshot
  def dump_while(&block)
    allow(BetterStructureSql::SectionBuilder).to receive(:new).and_wrap_original do |original, *arguments|
      PreparedDatabase.connect(@base_config.merge(database: @database), &block)
      original.call(*arguments)
    end
    dump
  ensure
    allow(BetterStructureSql::SectionBuilder).to receive(:new).and_call_original
  end

  def define_functions(session)
    session.execute(File.read(File.expand_path('../support/postgresql_bystanders.sql', __dir__)))
  end

  # @return [Array<String>] Kinds of what was created
  def surround(session, schema)
    define_functions(session)
    session.select_values("SELECT kind FROM pg_temp.surround('#{schema}')")
  end

  def create_bystanders
    connection.execute(<<~SQL)
      SET client_min_messages TO error;
      CREATE SCHEMA bystander;
      CREATE FOREIGN DATA WRAPPER bystander;
      CREATE SERVER bystander FOREIGN DATA WRAPPER bystander;
      CREATE PUBLICATION bystander FOR ALL TABLES;
    SQL
    surround(connection, 'bystander')
  end

  def change_tables
    changes = connection.select_rows('SELECT * FROM pg_temp.change_tables()').to_h
    expect(changes.fetch('check')).to be > 100
  end

  # Detached first: dropping a partition would take the foreign keys to its table with it
  def remove_bystanders(session)
    session.select_values(<<~SQL).each { |sql| session.execute(sql) }
      SELECT format('ALTER TABLE %s DETACH PARTITION %s', inhparent::regclass, inhrelid::regclass)
      FROM pg_inherits JOIN pg_class c ON c.oid = inhrelid
      WHERE c.relispartition AND c.relkind IN ('r', 'p') AND c.relnamespace = 'bystander'::regnamespace
    SQL
    remove(session, 'DROP SCHEMA bystander CASCADE; DROP FOREIGN DATA WRAPPER bystander CASCADE')
  end

  # Without the notices about everything that goes with it
  def remove(session, sql)
    session.execute('SET client_min_messages TO warning')
    session.raw_connection.exec(sql)
  end

  def expect_same_lines(actual, expected)
    expect([actual - expected, expected - actual]).to eq([[], []])
    expect(actual).to eq(expected)
  end

  it 'does not change with other schemas, foreign tables, members of extensions and publications' do
    expected = dump
    expect(create_bystanders).to eq([
      'check', 'child', 'column', 'copy', 'default', 'domain', 'foreign child', 'foreign default', 'foreign key', 'function',
      'member', 'member function', 'member view', 'partition', 'sequence view', 'statistics', 'view'
    ])
    expect_same_lines(dump, expected)

    # What the tables get now also reaches the children and partitions that are not dumped
    change_tables
    expected = dump
    expect_same_lines(dump_while { |other| remove_bystanders(other) }, expected)
    expect_same_lines(dump, expected)
  end

  it 'does not change with temporary tables of this session or another one' do
    expected = dump
    PreparedDatabase.connect(@base_config.merge(database: @database)) do |other|
      expect(surround(other, 'pg_temp')).to include('check', 'child', 'copy', 'default', 'sequence view', 'view')
      expect_same_lines(dump, expected)
      expect_same_lines(dump_while { remove(other, 'DISCARD TEMP') }, expected)
    end

    surround(connection, 'pg_temp')
    expect_same_lines(dump, expected)
  end

  # @return [Integer] How many commands the server accepted
  def optional(action, option)
    connection.select_values("SELECT accepted FROM pg_temp.#{action}_optional('#{option}')").sum
  end

  (BetterStructureSql::Configuration::TOGGLES.grep(/\Ainclude_/) - %i[include_events]).each do |option|
    it "does not change with what #{option} = false leaves out" do
      define_functions(connection)
      expected = dump(option => false)
      expect(optional(:create, option)).to be > 100 unless option == :include_extensions
      expect_same_lines(dump(option => false), expected)

      expect(optional(:drop, option)).to be > 0
      # What needed another one is gone now
      nil until optional(:drop, option).zero?
      expect_same_lines(dump(option => false), expected)
    end
  end
end
