# frozen_string_literal: true

require 'spec_helper'

RSpec.describe BetterStructureSql::Adapters::Registry do
  let(:connection) { instance_double(ActiveRecord::ConnectionAdapters::AbstractAdapter) }

  describe '.adapter_for' do
    context 'with auto detection' do
      it 'detects PostgreSQL adapter' do
        allow(connection).to receive(:adapter_name).and_return('PostgreSQL')
        adapter = described_class.adapter_for(connection, adapter_override: :auto)
        expect(adapter).to be_a(BetterStructureSql::Adapters::PostgresqlAdapter)
      end

      it 'detects PostGIS as PostgreSQL' do
        allow(connection).to receive(:adapter_name).and_return('PostGIS')
        adapter = described_class.adapter_for(connection, adapter_override: :auto)
        expect(adapter).to be_a(BetterStructureSql::Adapters::PostgresqlAdapter)
      end

      it 'detects MySQL adapter' do
        allow(connection).to receive(:adapter_name).and_return('Mysql2')
        allow(described_class).to receive(:require).with('mysql2').and_return(true)
        adapter = described_class.adapter_for(connection, adapter_override: :auto)
        expect(adapter).to be_a(BetterStructureSql::Adapters::MysqlAdapter)
      end

      it 'detects Trilogy as MySQL without requiring mysql2' do
        allow(connection).to receive(:adapter_name).and_return('Trilogy')
        allow(described_class).to receive(:require).with('trilogy').and_return(true)
        adapter = described_class.adapter_for(connection, adapter_override: :auto)
        expect(adapter).to be_a(BetterStructureSql::Adapters::MysqlAdapter)
        expect(described_class).not_to have_received(:require).with('mysql2')
      end

      it 'raises an actionable error when the driver gem is missing' do
        allow(connection).to receive(:adapter_name).and_return('Mysql2')
        allow(described_class).to receive(:require).with('mysql2').and_raise(LoadError, 'cannot load such file -- mysql2')
        expect do
          described_class.adapter_for(connection, adapter_override: :auto)
        end.to raise_error(BetterStructureSql::AdapterError, /requires the mysql2 gem.*gem "mysql2"/)
      end

      it 'names the gem that PostgreSQL needs as well' do
        allow(described_class).to receive(:require).with('pg').and_raise(LoadError, 'cannot load such file -- pg')

        expect { described_class.adapter_for(connection, adapter_override: :postgresql) }
          .to raise_error(BetterStructureSql::AdapterError, 'PostgreSQL support requires the pg gem (cannot load such file -- pg). Add to your Gemfile: gem "pg"')
      end

      it 'detects SQLite adapter' do
        allow(connection).to receive(:adapter_name).and_return('SQLite3')
        allow(described_class).to receive(:require).with('sqlite3').and_return(true)
        adapter = described_class.adapter_for(connection, adapter_override: :auto)
        expect(adapter).to be_a(BetterStructureSql::Adapters::SqliteAdapter)
      end

      it 'raises error for unsupported adapter' do
        allow(connection).to receive(:adapter_name).and_return('Oracle')
        expect do
          described_class.adapter_for(connection, adapter_override: :auto)
        end.to raise_error(BetterStructureSql::AdapterError, /Unsupported database adapter: Oracle/)
      end
    end

    context 'with manual override' do
      it 'uses PostgreSQL adapter when specified' do
        adapter = described_class.adapter_for(connection, adapter_override: :postgresql)
        expect(adapter).to be_a(BetterStructureSql::Adapters::PostgresqlAdapter)
      end

      it 'raises error for invalid adapter override' do
        expect do
          described_class.adapter_for(connection, adapter_override: :invalid)
        end.to raise_error(BetterStructureSql::ConfigurationError, /Invalid adapter: :invalid\. Valid options: :auto, :postgresql, :mysql, :sqlite/)
      end
    end

    it 'builds a new adapter every time, so what one dump read never reaches the next' do
      allow(connection).to receive(:adapter_name).and_return('PostgreSQL')
      allow(connection).to receive(:select_value).with('SELECT version()').and_return('PostgreSQL 16.4', 'PostgreSQL 17.2')

      versions = Array.new(2) { described_class.adapter_for(connection).database_version }

      expect(versions).to eq(%w[16.4 17.2])
    end
  end
end
