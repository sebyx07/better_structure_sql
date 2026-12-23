# frozen_string_literal: true

# Entry point of bin/bench: ruby benchmark/run.rb <tables> <file|directory> [PostgreSQL URL]
require_relative 'dump_benchmark'

# The costs of the dump show while the load is still running, also through a pipe
$stdout.sync = true
tables, output, url = ARGV
exit(DumpBenchmark.new(url, tables: Integer(tables), directory: output == 'directory').run)
