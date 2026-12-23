# frozen_string_literal: true

require 'rails'
require 'active_record'
require 'tmpdir'
require_relative '../lib/better_structure_sql'
require_relative 'phase_clock'
require_relative 'synthetic_schema'

# Dumps a synthetic schema, loads the dump into an empty database and prints what each
# phase costs. Run it through bin/bench.
class DumpBenchmark
  # The fastest run is the one least disturbed by the rest of the machine
  RUNS = 3

  # Statements per transaction while the schema is created: all of them in one would need
  # more locks than a PostgreSQL server allows by default
  BATCH = 200

  # FileWriter and SchemaLoader need Rails.root and Rails.logger
  class Application < Rails::Application
    config.root = Dir.mktmpdir('bss_bench')
  end
  Rails.logger = Logger.new(nil)

  # @param url [String, nil] PostgreSQL database, whose server two more are created on and dropped again (nil: SQLite)
  # @param tables [Integer] Number of tables
  # @param directory [Boolean] Benchmark the multi-file dump
  def initialize(url, tables:, directory:)
    @url = url && URI.parse(url)
    @tables = tables
    @databases = %w[source target].index_with { |role| @url ? "bss_bench_#{role}_#{SecureRandom.hex(6)}" : Rails.root.join("#{role}.sqlite3").to_s }
    @configuration = BetterStructureSql::Configuration.new.tap { |c| c.output_path = directory ? 'structure' : 'structure.sql' }
  end

  # @return [Boolean] Whether the loaded dump dumps to the same bytes again
  def run
    create_databases if @url
    create_schema
    watch_phases
    content = benchmark_dump
    identical = benchmark_load == content
    puts "dump of the loaded dump: #{identical ? 'identical' : 'DIFFERENT'}"
    identical
  ensure
    FileUtils.rm_rf(Rails.root)
    drop_databases if @url
  end

  private

  attr_reader :configuration

  def connection = ActiveRecord::Base.connection

  def connect(role)
    name = @databases.fetch(role)
    ActiveRecord::Base.establish_connection(@url ? @url.dup.tap { |url| url.path = "/#{name}" }.to_s : { adapter: 'sqlite3', database: name })
  end

  def create_databases
    ActiveRecord::Base.establish_connection(@url.to_s)
    @databases.each_value { |name| connection.create_database(name) }
  end

  def drop_databases
    ActiveRecord::Base.establish_connection(@url.to_s)
    @databases.each_value { |name| connection.drop_database(name) }
  end

  def create_schema
    connect('source')
    statements = SyntheticSchema.new(dialect: @url ? :postgresql : :sqlite, tables: @tables).statements
    statements.each_slice(BATCH) { |batch| connection.transaction { batch.each { |sql| connection.execute(sql) } } }
  end

  def watch_phases
    @clock = PhaseClock.new
    @clock.watch(adapter.class, :with_dump_session, phase: :session)
    @clock.watch(adapter.class, *adapter.public_methods.grep(/\Afetch_/))
    @clock.watch(BetterStructureSql::SectionBuilder, :build, phase: :generate)
    @clock.watch(BetterStructureSql::Section, :to_sql, phase: :render)
    @clock.watch(BetterStructureSql::FileWriter, :write_single_file, :write_multi_file, :write_manifest, phase: :write)
  end

  def adapter = BetterStructureSql::Adapters::Registry.adapter_for(connection)

  def dump
    BetterStructureSql::Dumper.new(configuration, connection).dump(store_version: false)
  end

  # @return [String, Hash] The dump
  def benchmark_dump
    reset_peak_memory
    runs = Array.new(RUNS) do
      GC.start
      @clock.reset
      content = @clock.measure(:other) { dump }
      [@clock.phases, @clock.total, content]
    end
    phases, total, content = runs.min_by { |_, cost, _| cost.seconds }

    puts "\n#{connection.adapter_name} #{adapter.database_version}: #{@tables} tables, #{bytes(content).fdiv(1.megabyte).round(1)} MB dump, fastest of #{RUNS}"
    puts 'phase                        seconds       cpu   queries     objects'
    phases.merge(dump: total).each { |phase, cost| print_cost(phase, cost) }
    puts "peak memory: #{peak_memory || 'unknown (needs Linux)'}"
    content
  end

  # @return [String, Hash] The dump of the loaded database
  def benchmark_load
    connect('target')
    @clock.reset
    @clock.measure(:load) { BetterStructureSql::SchemaLoader.new(configuration).load }
    print_cost(:load, @clock.total)
    dump
  end

  def print_cost(phase, cost)
    # A fetch without a query is an object type this database does not have
    return if cost.queries.zero? && phase.start_with?('fetch_')

    puts format('%-26s %9.3f %9.3f %9d %11d', phase, cost.seconds, cost.cpu, cost.queries, cost.objects)
  end

  # A multi-file dump returns its files by path
  def bytes(content) = content.is_a?(Hash) ? content.values.sum(&:bytesize) : content.bytesize

  # Resident memory is only tracked by the kernel on Linux
  def reset_peak_memory
    File.write('/proc/self/clear_refs', '5') if File.exist?('/proc/self/clear_refs')
  end

  def peak_memory
    "#{File.read('/proc/self/status')[/^VmHWM:\s+(\d+)/, 1].to_i / 1024} MB" if File.exist?('/proc/self/status')
  end
end
