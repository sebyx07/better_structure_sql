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
  end
end
