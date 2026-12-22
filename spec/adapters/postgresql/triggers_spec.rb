# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../lib/better_structure_sql/adapters/postgresql_adapter'

RSpec.describe BetterStructureSql::Adapters::Postgresql::Triggers do
  let(:connection) { ActiveRecord::Base.connection }
  let(:adapter)    { BetterStructureSql::Adapters::PostgresqlAdapter.new(connection) }
  let(:generator)  { BetterStructureSql::Generators::TriggerGenerator.new(BetterStructureSql::Configuration.new, adapter) }

  before { skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i) }

  # As on spatial_ref_sys of PostGIS. The catalog does not tell a trigger the extension creates from one the user adds.
  it 'keeps a trigger the user added to a table of an extension, and leaves out those of the extension' do
    connection.execute(<<~SQL)
      CREATE EXTENSION IF NOT EXISTS unaccent;
      CREATE FUNCTION triggers_guard() RETURNS trigger LANGUAGE plpgsql AS 'BEGIN RETURN NEW; END';
      CREATE FUNCTION triggers_audit() RETURNS trigger LANGUAGE plpgsql AS 'BEGIN RETURN NEW; END';
      CREATE TABLE triggers_member (id int);
      CREATE TRIGGER of_extension BEFORE INSERT ON triggers_member FOR EACH ROW EXECUTE FUNCTION triggers_guard();
      CREATE TRIGGER of_extension_builtin BEFORE UPDATE ON triggers_member FOR EACH ROW EXECUTE FUNCTION suppress_redundant_updates_trigger();
      ALTER EXTENSION unaccent ADD FUNCTION triggers_guard();
      ALTER EXTENSION unaccent ADD TABLE triggers_member;
      CREATE TRIGGER of_user AFTER INSERT ON triggers_member FOR EACH ROW EXECUTE FUNCTION triggers_audit();
      ALTER TABLE triggers_member DISABLE TRIGGER of_user;
    SQL

    statements = adapter.fetch_triggers(connection).map { |trigger| generator.generate(trigger) }
    expect(statements).to eq([<<~SQL.chomp])
      CREATE TRIGGER of_user AFTER INSERT ON public.triggers_member FOR EACH ROW EXECUTE FUNCTION triggers_audit();
      ALTER TABLE ONLY "public"."triggers_member" DISABLE TRIGGER "of_user";
    SQL
  end
end
