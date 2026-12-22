# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::StatisticsGenerator do
  include_context 'with a generator'

  let(:statistics) do
    { table: 'users', name: 'users "city"', definition: 'CREATE STATISTICS public."users ""city""" (mcv) ON city, zip FROM users',
      target: 0, comment: "It's correlated" }
  end

  it 'generates the definition alone without target and comment' do
    expect(generator.generate(statistics.merge(target: nil, comment: nil)))
      .to eq('CREATE STATISTICS public."users ""city""" (mcv) ON city, zip FROM users;')
  end

  it 'sets the statistics target, zero included, and the comment' do
    expect(generator.generate(statistics)).to eq(<<~SQL.chomp)
      CREATE STATISTICS public."users ""city""" (mcv) ON city, zip FROM users;
      ALTER STATISTICS "users ""city""" SET STATISTICS 0;
      COMMENT ON STATISTICS "users ""city""" IS 'It''s correlated';
    SQL
  end

  it 'leaves the comment out when comments are not included' do
    config.include_comments = false

    expect(generator.generate(statistics.merge(target: nil)))
      .to eq('CREATE STATISTICS public."users ""city""" (mcv) ON city, zip FROM users;')
  end
end
