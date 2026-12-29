# frozen_string_literal: true

require 'rails_helper'
require 'support/schema_fuzzer'

# Schemas nobody thought of: each must survive dump -> load -> dump. Which seeds run: SchemaFuzzer.seeds
RSpec.describe 'Round trip of fuzzed schemas' do
  before(:all) { RSpec.configuration.reporter.message("\nFuzzing seeds #{SchemaFuzzer.seeds.inspect}") }

  def expect_round_trips(databases)
    runner = SchemaFuzzer::Runner.new(databases)
    accepted = rejected = 0
    SchemaFuzzer.seeds.each do |seed|
      result = runner.run(seed)
      raise RSpec::Expectations::ExpectationNotMetError, result.report if result.failure

      accepted += result.accepted
      rejected += result.rejections.size
    end
    return if SchemaFuzzer.seeds.one? # Rejections are rare, but one small schema can have several

    # A generator whose statements are mostly rejected would prove nothing
    expect(rejected).to be < accepted / 10
  end

  context 'with PostgreSQL' do
    before(:all) do
      skip 'requires a PostgreSQL DATABASE_URL' unless ActiveRecord::Base.connection.adapter_name.match?(/postg/i)

      @databases = SchemaFuzzer::PostgresqlDatabases.new
    end

    after(:all) { @databases&.close }

    it('loads every dump into the same schema') { expect_round_trips(@databases) }

    it 'does not blame the dump for a materialized view that the source cannot fill any more' do
      statements = [
        'CREATE TABLE t (id int)', "CREATE FUNCTION f() RETURNS SETOF public.t LANGUAGE sql AS 'SELECT * FROM public.t'",
        'CREATE MATERIALIZED VIEW m AS SELECT count(*) AS n FROM f()', 'ALTER TABLE t RENAME TO renamed'
      ]

      expect(SchemaFuzzer::Runner.new(@databases).replay(statements.map { |sql| SchemaFuzzer::Statement.new(head: sql) }, :single_file)).to be_nil
      expect(@databases.execute('REFRESH MATERIALIZED VIEW m')).to include('relation "public.t" does not exist')
    end
  end

  context 'with SQLite' do
    before(:all) { @databases = SchemaFuzzer::SqliteDatabases.new }

    after(:all) { @databases.close }

    it('loads every dump into the same schema') { expect_round_trips(@databases) }

    it 'resets both databases independently, including after a previous reset' do
      2.times do
        @databases.reset
        source = @databases.connection(:source)
        target = @databases.connection(:target)
        expect(source.tables).to be_empty
        expect(target.tables).to be_empty
        source.execute('CREATE TABLE source_only (id INTEGER)')
        expect(target.tables).to be_empty
        target.execute('CREATE TABLE target_only (id INTEGER)')
        expect(source.tables).to eq(['source_only'])
      end
    end

    it 'round trips seed 509463 repeatedly from empty databases' do
      runner = SchemaFuzzer::Runner.new(@databases)
      2.times do
        result = runner.run(509_463, shrink: false)
        expect(result.failure).to be_nil, result.failure&.difference
      end
    end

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

  it 'goes on while the end of one part makes another one needless' do
    statements = [%w[a x], %w[b y]].map { |parts| SchemaFuzzer::Statement.new(head: '', parts:, tail: '') }

    shrunk = SchemaFuzzer::Shrinker.shrink(statements) do |candidate|
      parts = candidate.map(&:parts)
      candidate.size == 2 && parts.first.include?('x') && parts.last.include?('y') && (parts.first.include?('a') || parts.last.exclude?('b'))
    end

    expect(shrunk.map(&:parts)).to eq([['x'], ['y']])
  end

  it 'tells failures about different objects apart, also in errors' do
    signature = ->(kind, difference) { SchemaFuzzer::RoundTrip::Failure.new(kind:, difference:).signature }

    expect(signature['materialized view not filled', "audit_a\naudit_b"]).not_to eq(signature['materialized view not filled', 'audit_b'])
    expect(signature['load error', "x:12: ERROR: relation \"a\" does not exist\nLINE 3"]).to eq(signature['load error', 'x:7: ERROR: relation "a" does not exist'])
    expect(signature['load error', 'ERROR: relation "a" does not exist']).not_to eq(signature['load error', 'ERROR: relation "b" does not exist'])
  end
end
