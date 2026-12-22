# frozen_string_literal: true

require 'active_support/all'
require_relative 'schema_fuzzer/databases'
require_relative 'schema_fuzzer/postgresql_schema'
require_relative 'schema_fuzzer/sqlite_schema'
require_relative 'schema_fuzzer/round_trip'
require_relative 'schema_fuzzer/shrinker'

# Generates random valid schemas from a seed and checks that each survives
# dump -> load -> dump; a schema that does not is reduced to the statements that matter
#
#   BSS_FUZZ_SEED=42   check this seed only, e.g. the one a failure printed
#   BSS_FUZZ_RUNS=500  check that many consecutive seeds, from a random one on
module SchemaFuzzer
  # Checked on every run: one per layout. Only the canary draws random ones, so that a pull request
  # does not turn red over a schema it has nothing to do with
  FIXED_SEEDS = (1..3)

  # @return [Array<Integer>, Range<Integer>]
  def self.seeds
    @seeds ||= if ENV['BSS_FUZZ_SEED']
                 [Integer(ENV['BSS_FUZZ_SEED'])]
               elsif ENV['BSS_FUZZ_RUNS']
                 Random.rand(1_000_000).then { |first| first...(first + Integer(ENV['BSS_FUZZ_RUNS'])) }
               else
                 FIXED_SEEDS
               end
  end

  Result = Data.define(:seed, :layout, :accepted, :rejections, :failure, :statements) do
    def report
      <<~TEXT
        Seed #{seed} (#{layout}): #{failure.kind}. Rerun with BSS_FUZZ_SEED=#{seed} on the same database version

        Minimal schema:
        #{statements.map { |statement| "#{statement}\n;" }.join("\n")}

        Difference (- only before the reload, + only after it):
        #{failure.difference}
      TEXT
    end
  end

  # Checks one seed at a time against a pair of databases
  class Runner
    def initialize(databases)
      @databases = databases
      @round_trip = RoundTrip.new(databases)
    end

    # The seed also picks the layout, so that a run covers all of them
    #
    # @return [Result] With the shrunk statements when the property does not hold
    def run(seed, layout: RoundTrip::LAYOUTS.keys[seed % RoundTrip::LAYOUTS.size], shrink: true)
      databases.reset
      schema = databases.schema(seed)
      schema.generate
      failure = round_trip.check(layout)
      statements = failure ? schema.statements : schema.generate_judged
      failure ||= round_trip.judge
      accepted = statements.size
      if failure && shrink
        statements = Shrinker.shrink(statements) { |candidate| replay(candidate, layout)&.signature == failure.signature }
        failure = replay(statements, layout) || failure
      end
      Result.new(seed:, layout:, accepted:, rejections: schema.rejections, failure:, statements:)
    end

    # Checks a list of statements in empty databases
    #
    # @return [RoundTrip::Failure, nil]
    def replay(statements, layout)
      databases.reset
      judged, compared = statements.partition(&:judged)
      compared.each { |statement| databases.execute(statement.to_s) }
      failure = round_trip.check(layout)
      return failure if failure

      judged.each { |statement| databases.execute(statement.to_s) }
      round_trip.judge
    end

    private

    attr_reader :databases, :round_trip
  end
end
