# frozen_string_literal: true

require 'rails_helper'

# The order of a dump must not depend on the default collation of the database: a developer's
# server and CI often differ. Names that byte order and ICU sort differently, for every kind of object.
class CollationSpecRecord < ActiveRecord::Base
  self.abstract_class = true
end

RSpec.describe 'Dumps of one schema under two default collations' do
  let(:names) { %w[a_b aB ab a1 a10 a2 é e f É Zz zz z_z] }
  let(:types) { ['integer', 'text', 'VARIADIC text[]'] }

  # Here and not in the example, which runs in a transaction: CREATE DATABASE cannot
  before(:all) do
    connection = ActiveRecord::Base.connection
    skip 'requires PostgreSQL 15 or newer' unless connection.adapter_name.match?(/postg/i) && connection.database_version >= 150_000

    @base_config = ActiveRecord::Base.connection_db_config.configuration_hash
    @databases = { 'c' => "LOCALE 'C'", 'icu' => "LOCALE_PROVIDER icu ICU_LOCALE 'en' LOCALE 'C'" }.map do |name, options|
      "#{@base_config[:database]}_collation_#{name}".tap do |database|
        connection.drop_database(database)
        connection.execute("CREATE DATABASE #{connection.quote_table_name(database)} TEMPLATE template0 ENCODING 'UTF8' #{options}")
      end
    end
  end

  after(:all) do
    CollationSpecRecord.remove_connection
    @databases&.each { |database| ActiveRecord::Base.connection.drop_database(database) }
  end

  def statements_for(name)
    [
      %(CREATE TYPE "type #{name}" AS ENUM ('b', 'a')), %(CREATE DOMAIN "domain #{name}" AS integer CONSTRAINT "check #{name}" CHECK (VALUE > 0)),
      %(CREATE COLLATION "collation #{name}" (LOCALE = 'C')), %(CREATE TEXT SEARCH CONFIGURATION "search #{name}" (COPY = simple)),
      %(CREATE SEQUENCE "sequence #{name}"), %(CREATE FUNCTION "function #{name}"() RETURNS integer LANGUAGE sql AS 'SELECT 1'),
      %(CREATE TABLE "table #{name}" (id integer PRIMARY KEY, x integer)), %(ALTER TABLE shared ADD CONSTRAINT "check #{name}" CHECK (id > 0)),
      %(ALTER TABLE shared ADD CONSTRAINT "key #{name}" FOREIGN KEY (id) REFERENCES "table #{name}"), %(CREATE INDEX "index #{name}" ON shared (id)),
      %(CREATE STATISTICS "statistics #{name}" ON id, x FROM shared), %(CREATE VIEW "view #{name}" AS SELECT 1 AS one),
      %(CREATE MATERIALIZED VIEW "matview #{name}" AS SELECT 1 AS one), %(CREATE POLICY "policy #{name}" ON shared),
      %(CREATE RULE "rule #{name}" AS ON UPDATE TO shared DO ALSO NOTHING),
      %(CREATE TRIGGER "trigger #{name}" BEFORE UPDATE ON shared FOR EACH ROW EXECUTE FUNCTION suppress_redundant_updates_trigger()),
      *%w[TYPE DOMAIN SEQUENCE VIEW TABLE].map { |kind| %(COMMENT ON #{kind} "#{kind.downcase} #{name}" IS 'x') },
      %(COMMENT ON INDEX "index #{name}" IS 'x'), %(COMMENT ON TRIGGER "trigger #{name}" ON shared IS 'x')
    ]
  end

  def dump_of(database)
    CollationSpecRecord.establish_connection(@base_config.merge(database:))
    connection = CollationSpecRecord.connection
    connection.execute('CREATE TABLE shared (id integer, x integer)')
    names.flat_map { |name| statements_for(name) }.each { |sql| connection.execute(sql) }
    types.each do |type|
      connection.execute("CREATE FUNCTION overloaded(#{type}) RETURNS integer LANGUAGE sql AS 'SELECT 1'")
      connection.execute("COMMENT ON FUNCTION overloaded(#{type}) IS 'x'")
    end
    Dir.mktmpdir do |directory|
      config = BetterStructureSql::Configuration.new.tap { |c| c.output_path = File.join(directory, 'structure.sql') }
      BetterStructureSql::Dumper.new(config, connection).dump(store_version: false)
    end
  end

  it 'are byte-identical' do
    byte_order, icu = @databases.map { |database| dump_of(database) }

    expect(byte_order).to include('"trigger é"', 'overloaded(VARIADIC text[])')
    expect(icu).to eq(byte_order)
  end
end
