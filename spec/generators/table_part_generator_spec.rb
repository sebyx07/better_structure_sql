# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::TablePartGenerator do
  include_context 'with a generator'

  it 'sets a column default' do
    expect(generator.generate(table: 'Orders', column: 'order', default: 'public.next_number()'))
      .to eq('ALTER TABLE "Orders" ALTER COLUMN "order" SET DEFAULT public.next_number();')
  end

  it 'drops the default a table got from its parent' do
    expect(generator.generate(table: 'orders_1', column: 'number', default: nil)).to eq('ALTER TABLE "orders_1" ALTER COLUMN "number" DROP DEFAULT;')
  end

  it 'adds a CHECK constraint with the definition as it is' do
    expect(generator.generate(table: 'orders', constraint: 'say "ok"', definition: 'CHECK (valid(orders.*)) NOT VALID'))
      .to eq('ALTER TABLE "orders" ADD CONSTRAINT "say ""ok""" CHECK (valid(orders.*)) NOT VALID;')
  end
end
