# frozen_string_literal: true

require 'rails_helper'
require 'support/schema_fuzzer'

# Schemas nobody thought of: each must survive dump -> load -> dump. Which seeds run: SchemaFuzzer.seeds
RSpec.describe 'Round trip of fuzzed schemas' do
  before(:all) { RSpec.configuration.reporter.message("\nFuzzing seeds #{SchemaFuzzer.seeds.inspect}") }

  def expect_round_trips(databases)
    runner = SchemaFuzzer::Runner.new(databases)
    results = SchemaFuzzer.seeds.map do |seed|
      runner.run(seed).tap { |result| raise RSpec::Expectations::ExpectationNotMetError, result.report if result.failure }
    end
    return if results.one? # Rejections are rare, but one small schema can have several

    # A generator whose statements are mostly rejected would prove nothing
    expect(results.sum { |result| result.rejections.size }).to be < results.sum(&:accepted) / 10
  end

  context 'with PostgreSQL' do
    before(:all) do
      skip 'requires a PostgreSQL DATABASE_URL' unless ActiveRecord::Base.connection.adapter_name.match?(/postg/i)

      @databases = SchemaFuzzer::PostgresqlDatabases.new
    end

    after(:all) { @databases&.close }

    it('loads every dump into the same schema') { expect_round_trips(@databases) }
  end

  context 'with SQLite' do
    before(:all) { @databases = SchemaFuzzer::SqliteDatabases.new }

    after(:all) { @databases.close }

    it('loads every dump into the same schema') { expect_round_trips(@databases) }

    it 'builds the same schema from the same seed' do
      first, second = Array.new(2) do
        @databases.reset
        @databases.schema(7).generate.map(&:to_s)
      end

      expect(second).to eq(first)
    end
  end

  it 'reduces a failing schema to the statements and parts that matter' do
    statements = %w[a b c d e].map { |name| SchemaFuzzer::Statement.new(head: "#{name} (", parts: %w[1 2 3], tail: ')') }

    shrunk = SchemaFuzzer::Shrinker.shrink(statements) do |candidate|
      candidate.any? { |statement| statement.to_s.match?(/\Ab .*2/m) } && candidate.any? { |statement| statement.to_s.start_with?('d') }
    end

    expect(shrunk.map(&:to_s)).to eq(['b (2)', 'd ()'])
  end
end
