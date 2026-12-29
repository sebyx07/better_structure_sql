# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::TableSettingGenerator do
  include_context 'with a generator'

  it 'renders replica identities' do
    expect(generator.generate(table: 'Users', replica_identity: 'FULL')).to eq('ALTER TABLE ONLY "Users" REPLICA IDENTITY FULL;')
    expect(generator.generate(table: 'users', replica_identity: 'USING INDEX', index: 'users_"code"'))
      .to eq('ALTER TABLE ONLY "users" REPLICA IDENTITY USING INDEX "users_""code""";')
  end

  it 'renders the clustering index' do
    expect(generator.generate(table: 'users', cluster_index: 'Users_name')).to eq('ALTER TABLE "users" CLUSTER ON "Users_name";')
  end

  it 'renders the statistics targets of constraint indexes in the given order' do
    targets = [{ index: 'users_excl', position: 1, target: 50 }, { index: 'Users part', position: 2, target: -1 }]

    expect(generator.generate(table: 'users', statistics_targets: targets)).to eq(<<~SQL.chomp)
      ALTER INDEX "users_excl" ALTER COLUMN 1 SET STATISTICS 50;
      ALTER INDEX "Users part" ALTER COLUMN 2 SET STATISTICS -1;
    SQL
  end

  it 'renders constraints that are added once all tables exist' do
    constraint = { name: 'Positive', definition: 'CHECK ((n > 0)) NOT VALID' }

    expect(generator.generate(table: 'users', constraint:))
      .to eq('ALTER TABLE "users" ADD CONSTRAINT "Positive" CHECK ((n > 0)) NOT VALID;')
  end
end
