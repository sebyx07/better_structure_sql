# frozen_string_literal: true

require 'spec_helper'
require_relative '../../lib/better_structure_sql/adapters/mysql_adapter'

RSpec.describe BetterStructureSql::Adapters::MysqlAdapter do
  let(:connection) { double('ActiveRecord::Connection') }
  let(:adapter)    { described_class.new(connection) }

  describe '#fetch_extensions' do
    it 'returns empty array (MySQL does not support extensions)' do
      expect(adapter.fetch_extensions(connection)).to eq([])
    end
  end

  describe '#fetch_custom_types' do
    it 'returns empty array (MySQL does not have custom types like PostgreSQL)' do
      expect(adapter.fetch_custom_types(connection)).to eq([])
    end
  end

  # Stub the server version and route each query to canned rows
  def stub_server(version = '8.0.35')
    allow(connection).to receive(:select_value).with('SELECT VERSION()').and_return(version)
  end

  def stub_rows(pattern, rows)
    allow(connection).to receive(:select_rows).with(pattern).and_return(rows)
  end

  describe '#fetch_materialized_views' do
    it 'returns empty array (MySQL does not support materialized views)' do
      expect(adapter.fetch_materialized_views(connection)).to eq([])
    end
  end

  describe 'capability methods' do
    it 'returns false for PostgreSQL-specific features' do
      expect(adapter.supports_extensions?).to be false
      expect(adapter.supports_materialized_views?).to be false
      expect(adapter.supports_custom_types?).to be false
      expect(adapter.supports_domains?).to be false
    end

    it 'returns true for supported features' do
      expect(adapter.supports_functions?).to be true
      expect(adapter.supports_triggers?).to be true
    end

    it 'supports check constraints for MySQL 8.0.16+' do
      allow(connection).to receive(:select_value).and_return('8.0.35')

      expect(adapter.supports_check_constraints?).to be true
    end

    it 'supports check constraints for MariaDB 10.2+' do
      allow(connection).to receive(:select_value).and_return('10.6.18-MariaDB')

      expect(adapter.supports_check_constraints?).to be true
    end

    it 'does not support check constraints for MySQL < 8.0.16' do
      allow(connection).to receive(:select_value).and_return('5.7.44')

      expect(adapter.supports_check_constraints?).to be false
    end
  end

  describe '#database_version' do
    it 'detects MySQL version' do
      allow(connection).to receive(:select_value).and_return('8.0.35-log')

      expect(adapter.database_version).to eq('8.0.35')
    end
  end

  describe '#parse_version' do
    it 'parses MySQL version string' do
      expect(adapter.parse_version('8.0.35')).to eq('8.0.35')
      expect(adapter.parse_version('5.7.44-log')).to eq('5.7.44')
    end

    it 'returns unknown for invalid version' do
      expect(adapter.parse_version('invalid')).to eq('unknown')
    end
  end
end
