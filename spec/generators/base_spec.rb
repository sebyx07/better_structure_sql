# frozen_string_literal: true

require 'spec_helper'
require_relative '../../lib/better_structure_sql/adapters/mysql_adapter'
require_relative '../../lib/better_structure_sql/adapters/postgresql_adapter'

RSpec.describe BetterStructureSql::Generators::Base do
  def quote(identifier, adapter = nil)
    described_class.new(BetterStructureSql::Configuration.new, adapter).send(:quote_identifier, identifier)
  end

  describe 'identifier quoting' do
    it 'uses backticks, doubling embedded ones, on MySQL' do
      expect(quote('a`b"c', BetterStructureSql::Adapters::MysqlAdapter.new(nil))).to eq('`a``b"c`')
    end

    it 'uses double quotes, doubling embedded ones, on PostgreSQL and without an adapter' do
      expect(quote('a"b`c', BetterStructureSql::Adapters::PostgresqlAdapter.new(nil))).to eq('"a""b`c"')
      expect(quote('a"b`c')).to eq('"a""b`c"')
    end

    it 'follows the dumped database, not the primary connection of the application' do
      allow(ActiveRecord::Base).to receive(:connection).and_raise('must not be used')

      expect(quote('users', BetterStructureSql::Adapters::MysqlAdapter.new(nil))).to eq('`users`')
    end
  end
end
