# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::Base do
  include_context 'with a generator'

  describe 'identifier quoting' do
    it 'uses double quotes, doubling embedded ones, on PostgreSQL' do
      expect(generator.send(:quote_identifier, 'a"b`c')).to eq('"a""b`c"')
    end

    context 'with MySQL' do
      let(:adapter) { BetterStructureSql::Adapters::MysqlAdapter.new(nil) }

      it 'uses backticks, doubling embedded ones' do
        expect(generator.send(:quote_identifier, 'a`b"c')).to eq('`a``b"c`')
      end

      it 'follows the dumped database, not the primary connection of the application' do
        allow(BetterStructureSql).to receive(:connection).and_raise('must not be used')

        expect(generator.send(:quote_identifier, 'users')).to eq('`users`')
      end
    end
  end
end
