# frozen_string_literal: true

require 'better_structure_sql/schema_merge'

# Dump, load the dump into an empty database, dump again: once per output layout. Shared by the
# three integration apps; each one's .rake file says how its database describes itself.
#
# Both dumps must be byte-identical and both databases must describe themselves the same way. The
# second check catches an object that is lost or altered identically on both sides of the cycle.
module RoundTrip
  # Layout => extension of the output path and settings on top of the app's own
  LAYOUTS = {
    single_file: ['.sql', {}],
    multi_file: ['', { file_layout: :chunked, max_lines_per_file: 20 }],
    per_object: ['', { file_layout: :per_object }]
  }.freeze

  module_function

  # Round trip of the migrated development database through the test database
  #
  # @yield [connection] Returns the server's own description of every object, as text
  def check_app!(**, &)
    source, target = %w[development test].map { |env| ActiveRecord::Base.configurations.find_db_config(env) }
    check!(source, target, 'app', **, &)
  end

  # @param source [ActiveRecord::DatabaseConfigurations::DatabaseConfig] Database to dump, only read
  # @param target [ActiveRecord::DatabaseConfigurations::DatabaseConfig] Database to load into, emptied first
  # @param name [String] Directory under tmp/round_trip that keeps the dumps
  # @param load [#call] Loads the dump at a path into the target, called with both
  def check!(source, target, name, load: method(:load_dump), &describe)
    $stdout.sync = true
    LAYOUTS.each do |layout, (extension, settings)|
      # Per database, so runs against several servers do not overwrite each other's files
      directory = Rails.root.join('tmp/round_trip', File.basename(source.database, '.*'), name, layout.to_s)
      directory.rmtree if directory.exist?

      write_state(source, directory.join('source'), extension, settings, &describe)
      check_merge!(directory.join('source'))
      ActiveRecord::Tasks::DatabaseTasks.purge(target)
      load.call(target, directory.join('source', "dump#{extension}"))
      write_state(target, directory.join('target'), extension, settings, &describe)

      fail_with_diff(name, layout, directory) unless identical?(directory)
      $stdout.puts "Round trip OK: #{name}, #{layout}"
    end
  end

  # Merging a dump with itself gives that dump, or it holds something the merge driver does not know
  def check_merge!(directory)
    directory.glob('**/*.{sql,json}').each do |file|
      text = file.read(encoding: 'UTF-8')
      merge = BetterStructureSql::SchemaMerge.for(file.to_s, text, text, text)
      abort "#{file} does not merge with itself: #{merge.conflicts.join(', ')}" unless merge.conflicts.empty? && merge.to_s == text
    end
  end

  def load_dump(target, path)
    ActiveRecord::Base.establish_connection(target)
    BetterStructureSql::SchemaLoader.new.load(path)
  end

  # Writes the dump of a database and, next to it, what the server says it holds
  def write_state(db_config, directory, extension, settings)
    connection = ActiveRecord::Base.establish_connection(db_config).lease_connection
    abort "#{db_config.database} has no tables: run db:migrate first" if connection.tables.empty?

    config = BetterStructureSql.configuration.dup
    config.output_path = directory.join("dump#{extension}")
    settings.each { |setting, value| config.public_send("#{setting}=", value) }
    BetterStructureSql::Dumper.new(config, connection).dump(store_version: false)
    directory.join('catalog.txt').write(yield(connection))
  end

  # A CI log is all that is left of a failed run, so it has to hold the difference
  def fail_with_diff(name, layout, directory)
    command = ['diff', '-ru', "#{directory}/source", "#{directory}/target"]
    IO.popen(command) { |diff| $stdout.puts diff.first(200) }
    abort "Round trip FAILED: #{name}, #{layout}. The whole difference: #{command.join(' ')}"
  end

  def identical?(directory)
    source, target = %w[source target].map do |side|
      directory.join(side).glob('**/*').select(&:file?).to_h { |file| [file.relative_path_from(directory.join(side)), file.binread] }
    end
    source == target
  end
end
