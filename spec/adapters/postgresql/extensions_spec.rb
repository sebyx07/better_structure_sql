# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../lib/better_structure_sql/adapters/postgresql_adapter'

RSpec.describe BetterStructureSql::Adapters::Postgresql::Extensions do
  let(:connection) { ActiveRecord::Base.connection }
  let(:extensions) { BetterStructureSql::Adapters::PostgresqlAdapter.new(connection).fetch_extensions(connection) }

  before { skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i) }

  it 'returns extensions by name when that order can load' do
    connection.execute(<<~SQL)
      CREATE EXTENSION IF NOT EXISTS unaccent;
      CREATE EXTENSION IF NOT EXISTS earthdistance CASCADE;
      CREATE EXTENSION IF NOT EXISTS btree_gin;
    SQL

    names = extensions.pluck(:name)
    expect(names).to eq(names.sort)
    expect(names).to include('btree_gin', 'cube', 'earthdistance', 'unaccent')
  end

  # The bundled extensions whose dependency sorts later (hstore_plperl needs plperl)
  # want a procedural language most servers do not ship, so the dependency is renamed.
  it 'returns an extension after the ones it requires' do
    connection.execute(<<~SQL)
      CREATE EXTENSION IF NOT EXISTS earthdistance CASCADE;
      CREATE EXTENSION IF NOT EXISTS unaccent;
      UPDATE pg_extension SET extname = 'z_cube' WHERE extname = 'cube';
    SQL

    created = %w[earthdistance unaccent z_cube]
    expect(extensions.select { |extension| created.include?(extension[:name]) }).to match([
      a_hash_including(name: 'z_cube'),
      a_hash_including(name: 'earthdistance', level: 1),
      a_hash_including(name: 'unaccent')
    ])
  end

  it 'returns extensions installed in pg_catalog, except plpgsql which every database has' do
    connection.execute('CREATE EXTENSION tsm_system_rows WITH SCHEMA pg_catalog')

    expect(extensions).to include(a_hash_including(name: 'tsm_system_rows', schema: 'pg_catalog'))
    expect(extensions.pluck(:name)).not_to include('plpgsql')
  end

  # "$user" in a search path stands for such a schema from the moment the dump has created it
  describe 'an extension in a schema named like the current role' do
    let(:role_schema) { connection.quote_column_name(connection.select_value('SELECT current_user')) }
    let(:config) { BetterStructureSql::Configuration.new }
    let(:tables) { "SELECT schemaname, tablename FROM pg_tables WHERE schemaname !~ '^(pg_|information_schema)' ORDER BY 1, 2" }

    def dump(path)
      config.output_path = path
      BetterStructureSql::Dumper.new(config, connection).dump(store_version: false)
    end

    before do
      connection.execute(<<~SQL)
        SET LOCAL search_path TO public;
        CREATE EXTENSION IF NOT EXISTS unaccent;
        CREATE TABLE search_people (id bigserial PRIMARY KEY);
        CREATE SCHEMA #{role_schema};
        CREATE EXTENSION hstore WITH SCHEMA #{role_schema};
        SET LOCAL search_path TO DEFAULT;
      SQL
    end

    %w[structure.sql structure].each do |name|
      it "comes back with everything else still in public (#{name})" do
        Dir.mktmpdir do |directory|
          first = dump(File.join(directory, name))
          created = connection.select_rows(tables)
          connection.execute("DROP SCHEMA #{role_schema} CASCADE; DROP SCHEMA public CASCADE; CREATE SCHEMA public")
          BetterStructureSql::SchemaLoader.new(config).load

          expect(connection.select_rows(tables)).to eq(created)
          expect(created).to include(%w[public search_people])
          expect(extensions).to include(a_hash_including(name: 'unaccent', schema: 'public'))
          expect(dump(File.join(directory, "again_#{name}"))).to eq(first)
        end
      end
    end

    it 'only drops "$user" from the configured search path' do
      adapter = BetterStructureSql::Adapters::PostgresqlAdapter.new(connection)

      expect(adapter.search_path_statement('"$user", "a,b", public')).to eq('SET search_path TO "a,b", public;')
      expect(adapter.search_path_statement('public')).to eq('SET search_path TO public;')
    end
  end

  it 'keeps "$user" in the search path of every other database' do
    connection.execute('CREATE SCHEMA search_extensions; CREATE EXTENSION hstore WITH SCHEMA search_extensions')
    adapter = BetterStructureSql::Adapters::PostgresqlAdapter.new(connection)

    expect(adapter.search_path_statement('"$user", public')).to eq('SET search_path TO "$user", public;')
    expect(adapter.dump_header).to eq(<<~SQL.strip)
      SET client_encoding = 'UTF8';
      SET standard_conforming_strings = on;
      SET check_function_bodies = false;
    SQL
  end
end
