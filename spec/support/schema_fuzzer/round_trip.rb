# frozen_string_literal: true

require 'tmpdir'

module SchemaFuzzer
  # The property every schema must have: its dump loads into an empty database, and
  # that database dumps to the same bytes, whatever the session, and has the same catalog
  class RoundTrip
    LAYOUTS = {
      single_file: { output_path: 'structure.sql' },
      chunked: { output_path: 'schema', max_lines_per_file: 20 },
      per_object: { output_path: 'schema', file_layout: :per_object }
    }.freeze
    MAX_DIFF_LINES = 40

    # kind: which part of the property broke; difference: lines only one side has, or the error
    Failure = Data.define(:kind, :difference) do
      # What must stay the same while a schema shrinks, so that it does not turn into another failure
      def signature
        first = difference.lines.first.to_s.chomp
        case kind
        when /error\z/ then [kind, (first[/ERROR: .*/] || first).gsub(/"[^"]*"|\d+/) { |part| part.start_with?('"') ? part : '?' }]
        when 'materialized view not filled' then [kind, first]
        else [kind, first[/[a-z]+|[A-Z]{2,}(?: [A-Z]{2,})*(?: IF NOT EXISTS)?(?: "[^"]*")?/]]
        end
      end
    end

    # @param databases [PostgresqlDatabases, SqliteDatabases]
    def initialize(databases)
      @databases = databases
    end

    # Checks the schema now in the source database
    #
    # @return [Failure, nil]
    def check(layout)
      Dir.mktmpdir do |directory|
        settings = LAYOUTS.fetch(layout).merge(output_path: File.join(directory, LAYOUTS.fetch(layout)[:output_path]))
        config = BetterStructureSql::Configuration.new.tap { |c| settings.each { |name, value| c.public_send("#{name}=", value) } }
        failure(config)
      end
    end

    # Asks the server whether the dump means the same as the schema now in the source database.
    # The comparison above cannot tell: both sides are spelled by the same rules.
    #
    # @return [Failure, nil]
    def judge
      changed = databases.changed_meanings
      Failure.new(kind: 'changed meaning', difference: changed.join("\n\n")) if changed.any?
    rescue ActiveRecord::StatementInvalid => e
      Failure.new(kind: 'judge error', difference: e.message)
    end

    private

    attr_reader :databases

    # The dump that is loaded is made in a session with unusual settings: it must be the one
    # of an ordinary session, and of the database it was loaded into.
    # A crash is a finding like any other: it is reported, with the schema that causes it
    def failure(config)
      stage = 'dump error'
      first = databases.hostile_session { dump(:source, config) }
      stage = 'load error'
      databases.with(:target) { BetterStructureSql::SchemaLoader.new(config).load }
      unfilled = databases.unfilled_views
      return Failure.new(kind: 'materialized view not filled', difference: unfilled.join("\n")) if unfilled.any?

      stage = 'second dump error'
      second = dump(:target, config)
      stage = 'dump error'
      plain = dump(:source, config)
      return difference('session-dependent dump', plain, first) if plain != first
      return difference('dump difference', plain, second) if plain != second

      source, target = %i[source target].map { |role| databases.fingerprint(role) }
      difference('catalog difference', source, target) if source != target
    rescue StandardError => e
      Failure.new(kind: stage, difference: "#{e.class}: #{e.message}\n#{e.backtrace.grep(/better_structure_sql/).first(5).join("\n")}")
    end

    # @return [Array<String>] Lines of every file of the dump, each with its file name in a multi-file dump
    def dump(role, config)
      FileUtils.rm_rf(config.output_path)
      databases.with(role) { BetterStructureSql::Dumper.new(config, ActiveRecord::Base.connection).dump(store_version: false) }
      return File.binread(config.output_path).lines if File.file?(config.output_path)

      Dir.glob('**/*', base: config.output_path).sort.select { |file| File.file?(File.join(config.output_path, file)) }.flat_map do |file|
        File.binread(File.join(config.output_path, file)).lines.map { |line| "#{file}: #{line}" }
      end
    end

    def difference(kind, expected, actual)
      lines = (expected - actual).map { |line| "- #{line.chomp}" } + (actual - expected).map { |line| "+ #{line.chomp}" }
      if lines.empty?
        index = expected.each_index.find { |position| expected[position] != actual[position] } || expected.size
        lines = ["- #{expected[index]&.chomp} (line #{index + 1}: same lines, other order)", "+ #{actual[index]&.chomp}"]
      end
      Failure.new(kind:, difference: lines.first(MAX_DIFF_LINES).join("\n").force_encoding(Encoding::UTF_8).scrub)
    end
  end
end
