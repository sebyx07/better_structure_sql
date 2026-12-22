# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::ForeignKeyGenerator do
  include_context 'with a generator'

  describe '#generate' do
    it 'adds the constraint with the definition of the adapter' do
      foreign_key = {
        table: 'Orders',
        name: 'orders_account_fk',
        definition: 'FOREIGN KEY (code, region) REFERENCES accounts(code, region) MATCH FULL ON DELETE SET NULL DEFERRABLE NOT VALID'
      }

      expect(generator.generate(foreign_key)).to eq(
        'ALTER TABLE "Orders" ADD CONSTRAINT "orders_account_fk" FOREIGN KEY (code, region) ' \
        'REFERENCES accounts(code, region) MATCH FULL ON DELETE SET NULL DEFERRABLE NOT VALID;'
      )
    end

    context 'with MySQL' do
      let(:adapter) { BetterStructureSql::Adapters::MysqlAdapter.new(nil) }
      let(:foreign_key) do
        { table: 'or`ders', name: 'fk', definition: 'FOREIGN KEY (`a`) REFERENCES `accounts` (`id`) ON DELETE CASCADE', settings: {} }
      end

      it 'quotes identifiers with backticks' do
        expect(generator.generate(foreign_key))
          .to eq('ALTER TABLE `or``ders` ADD CONSTRAINT `fk` FOREIGN KEY (`a`) REFERENCES `accounts` (`id`) ON DELETE CASCADE;')
      end

      it 'runs the statement with the session settings its table needs' do
        expect(generator.generate(foreign_key.merge(settings: { sql_mode: '' }))).to eq(<<~SQL.chomp)
          SET @saved_sql_mode = @@sql_mode, sql_mode = '';
          ALTER TABLE `or``ders` ADD CONSTRAINT `fk` FOREIGN KEY (`a`) REFERENCES `accounts` (`id`) ON DELETE CASCADE;
          SET sql_mode = @saved_sql_mode;
        SQL
      end
    end
  end
end
