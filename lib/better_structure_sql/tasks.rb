# frozen_string_literal: true

require 'json'

module BetterStructureSql
  # The work behind the rake tasks. Each public method returns the lines the task prints.
  #
  # One rule for every task. Exit 0: done, or nothing to do (schema versioning is off:
  # a deploy script may run db:schema:store in every environment). Exit 1: the task
  # could not do what was asked, and says why and what to do next on stderr. Where 1 is
  # an answer (a difference, an error the doctor found), that is exit 2, and so is any
  # other error: {attempt}. The other tasks leave those to rake, which prints the backtrace
  # and exits 1 as well.
  module Tasks
    # What db:schema:versions reads: everything but the stored schema itself, which can be large. Also the keys of
    # FORMAT=json, in this order
    VERSION_COLUMNS = %i[id format_type output_mode file_count pg_version content_hash created_at content_size].freeze

    SIZE_UNITS = %w[B KB MB GB].freeze

    VERSIONING_OFF = [
      'Schema versioning is not enabled.',
      'Enable it in config/initializers/better_structure_sql.rb:',
      '  config.enable_schema_versions = true'
    ].freeze

    NO_VERSIONS_TABLE = [
      'this database has no table for schema versions. Create it with:',
      '  rails generate better_structure_sql:migration',
      '  rails db:migrate'
    ].freeze

    class << self
      # Runs the block, or says why it could not and exits 2: for tasks whose exit status 1 is an answer, and nothing else
      #
      # @param action [String] What could not be done, for the message
      def attempt(action)
        yield
      rescue Error, ActiveRecord::ActiveRecordError => e
        could_not(action, e.message)
      rescue StandardError => e
        # A bug. Rake would print the same, and exit 1
        could_not(action, e.full_message(highlight: false))
      end

      # The databases that get a task of their own: as in Rails, none when there is only one.
      # Read once for all rake files, because reading config/database.yml runs its ERB.
      #
      # @return [Array<String>] Names in config/database.yml
      def database_names
        @database_names ||= [].tap do |names|
          tasks = ActiveRecord::Tasks::DatabaseTasks
          tasks.for_each(tasks.setup_initial_database_yaml) { |name| names << name }
        end
      end

      # Connects to one database of an application that has several
      #
      # @param name [String] Its name in config/database.yml
      # @yieldparam config [Configuration] Configuration for that database
      # @yieldparam connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Its connection
      # @return [Object] What the block returned
      # @raise [ConfigurationError] If the database has no SQL schema
      def with_database(name)
        db_config = ActiveRecord::Base.configurations.configs_for(env_name: Rails.env, name:)
        config = configuration_for(db_config)
        ActiveRecord::Tasks::DatabaseTasks.with_temporary_connection(db_config) { |connection| yield config, connection }
      end

      # @param name [String] Name of a database in config/database.yml
      # @return [Array<String>]
      def dump_database(name)
        with_database(name) { |config, connection| dump_schema(config, connection) }
      rescue Error => e
        abort "Error dumping schema: #{e.message}"
      end

      # @param name [String] Name of a database in config/database.yml
      # @return [Array<String>]
      def load_database(name)
        with_database(name) { |config| load_schema(config, dump_task: "db:schema:dump_better:#{name}") }
      rescue Error => e
        abort "Error loading schema: #{e.message}"
      end

      # @param config [Configuration] Configuration naming the file or directory to write
      # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database to dump
      # @return [Array<String>]
      def dump_schema(config = BetterStructureSql.configuration, connection = BetterStructureSql.connection)
        path = config.output_path
        abort "Error dumping schema: #{display(path)} is a Ruby schema, which Rails writes. #{ruby_schema_hint}" if path.end_with?('.rb')

        dumper = Dumper.new(config, connection)
        (output, objects), time = timed { counting_objects { dumper.dump(store_version: false) } }
        contents = output.is_a?(Hash) ? output.values : [output]

        [
          "Schema dumped to #{display(path)}",
          ("Total files: #{contents.size}" if output.is_a?(Hash)),
          "Total size: #{format_bytes(contents.sum(&:bytesize))}",
          ("Objects: #{objects.map { |kind, count| "#{kind}=#{count}" }.join(' ')}" if objects.any?),
          "Time: #{time}"
        ].compact
      rescue Error => e
        abort "Error dumping schema: #{e.message}"
      end

      # Loads into the database ActiveRecord::Base is connected to
      #
      # @param config [Configuration] Configuration naming the file or directory to load
      # @param dump_task [String] Task that writes it, named when it is missing
      # @return [Array<String>]
      def load_schema(config = BetterStructureSql.configuration, dump_task: 'db:schema:dump_better')
        path = config.output_path
        exists = Rails.root.join(path).exist?
        abort "Error loading schema: no schema found at #{display(path)}. Dump it from a migrated database first with: rails #{dump_task}" unless exists

        _, time = timed { SchemaLoader.new(config).load_and_record }
        ["Schema loaded from #{display(path)}", "Time: #{time}"]
      rescue Error => e
        abort "Error loading schema: #{e.message}"
      end

      # @return [Array<String>]
      def store_version
        return VERSIONING_OFF unless versioning?

        result = SchemaVersions.store_current

        lines = result.skipped? ? skipped_lines(result) : stored_lines(result.version)
        [*lines, "  Total versions: #{result.total_count}"]
      rescue Error => e
        abort "Error storing schema version: #{e.message}"
      end

      # @param format [String, nil] 'json' for a JSON array, nil for a table
      # @return [Array<String>]
      def list_versions(format: nil)
        abort "Unknown FORMAT=#{format}. Use FORMAT=json, or leave it out for a table" unless [nil, 'json'].include?(format)

        json = format == 'json'
        unless versioning?
          return VERSIONING_OFF unless json

          # A program reads the JSON: the hint must not be part of it
          warn VERSIONING_OFF
          return ['[]']
        end

        versions = stored_versions
        return [JSON.pretty_generate(versions.map { |version| version.as_json.slice(*VERSION_COLUMNS.map(&:to_s)) })] if json
        return no_versions if versions.empty?

        ['', "Schema Versions (#{versions.size} total)", '', *versions_table(versions)]
      rescue Error => e
        abort "Error listing schema versions: #{e.message}"
      end

      # @return [Array<String>]
      def delete_old_versions
        return VERSIONING_OFF unless versioning?

        limit = BetterStructureSql.configuration.schema_versions_limit
        return ['Retention limit is set to unlimited (0). No cleanup needed.'] if limit.zero?

        deleted = SchemaVersions.cleanup!
        ["Deleted #{deleted} old version(s)", "Retained #{SchemaVersions.count} version(s)", "Retention limit: #{limit}"]
      rescue Error => e
        abort "Error cleaning up schema versions: #{e.message}"
      end

      # Purges the database, then loads a stored version
      #
      # @param version_id [String, Integer, nil] Stored version
      # @param confirmed [Boolean] Whether the user accepted losing all data
      # @return [Array<String>]
      def restore_version(version_id, confirmed:)
        # ActiveRecord reads "1abc" as 1: only a whole number may choose what replaces the database
        abort "Usage: CONFIRM=1 rails db:schema:restore[VERSION_ID]. #{version_id_hint}" unless version_id.to_s.match?(/\A\d+\z/)

        abort "Version #{version_id} not found: #{NO_VERSIONS_TABLE.join("\n")}" unless SchemaVersion.table_exists?

        version = SchemaVersions.find(version_id)
        abort "Version #{version_id} not found. #{version_id_hint}" unless version

        db_config = ActiveRecord::Base.connection_db_config
        abort confirmation_message(version, db_config) unless confirmed

        SchemaVersions.restore(version, db_config:)
        ["Schema version #{version.id} restored into #{db_config.database}", *version_lines(version)]
      rescue Error => e
        abort "Error restoring schema version #{version_id}: #{e.message}"
      end

      private

      def could_not(action, reason)
        $stderr.puts "Could not #{action}: #{reason}" # rubocop:disable Style/StderrPuts -- warn is silent under ruby -W0
        exit 2
      end

      # The configuration describes the primary database. Another one keeps the schema path Rails
      # gives it (schema_dump in config/database.yml overrides it) and may run on another server.
      def configuration_for(db_config)
        return BetterStructureSql.configuration if db_config.primary? && db_config.configuration_hash[:schema_dump] != false

        BetterStructureSql.configuration.dup.tap do |config|
          config.output_path = schema_path(db_config)
          config.adapter = :auto
        end
      end

      def schema_path(db_config)
        name = db_config.name
        # Rails 8.1 has a schema_format per database; the one of the application does not count, these tasks write SQL
        format = db_config.configuration_hash.fetch(:schema_format, :sql).to_sym
        path = ActiveRecord::Tasks::DatabaseTasks.schema_dump_path(db_config, format)
        raise ConfigurationError, "the #{name} database has no schema file: schema_dump is false in config/database.yml" unless path
        return path unless path.end_with?('.rb')

        raise ConfigurationError, "the #{name} database has a Ruby schema, #{display(path)}. " \
                                  "Use rails db:schema:dump:#{name} and db:schema:load:#{name}"
      end

      # The same text on every machine, for a path below the application's root
      def display(path)
        root = Rails.root.to_s
        path.delete_prefix("#{root}/")
      end

      # @return [Array(Object, String)] What the block returned, and how long it took ("0.42 s")
      def timed
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        result = yield
        [result, format('%.2f s', Process.clock_gettime(Process::CLOCK_MONOTONIC) - started)]
      end

      # @return [Array(Object, Hash)] What the block returned, and the objects it dumped ({ tables: 12, indexes: 30 })
      def counting_objects(&)
        objects = {}
        # The migrations section is one INSERT, not an object of the schema
        count = ->(event) { objects = event.payload.fetch(:objects, {}).except(:migrations) }
        [ActiveSupport::Notifications.subscribed(count, 'dump.better_structure_sql', &), objects]
      end

      # @return [String] "512 B", "1.50 KB"
      def format_bytes(bytes)
        return "#{bytes} B" if bytes < 1024

        exponent = [Math.log(bytes, 1024).floor, SIZE_UNITS.size - 1].min
        format('%<size>.2f %<unit>s', size: bytes.fdiv(1024**exponent), unit: SIZE_UNITS[exponent])
      end

      def version_id_hint
        'List the numbers of the stored versions with: rails db:schema:versions'
      end

      def ruby_schema_hint
        'Run rails db:schema:dump, or set config.output_path to a .sql file or a directory'
      end

      # Validates too: a negative schema_versions_limit would delete every version
      def versioning?
        config = BetterStructureSql.configuration
        config.validate!
        config.enable_schema_versions
      end

      def stored_versions
        # The first one raises when there is no database, the second one for a table of version 0.1.0
        return [] unless SchemaVersion.table_exists? && SchemaVersions.table_exists?

        SchemaVersion.select(*VERSION_COLUMNS).order(created_at: :desc, id: :desc).to_a
      end

      def no_versions
        return ['No schema versions stored yet. Store one with: rails db:schema:store'] if SchemaVersion.table_exists?

        hint, *commands = NO_VERSIONS_TABLE
        ["No schema versions stored yet: #{hint}", *commands]
      end

      def versions_table(versions)
        rows = [%w[ID Format Mode Files Database Hash Created Size]] + versions.map { |version| version_row(version) }
        widths = rows.transpose.map { |column| column.map(&:length).max }
        lines = rows.map { |row| row.zip(widths).map { |value, width| value.ljust(width) }.join(' | ').rstrip }
        lines.insert(1, '-' * lines.map(&:length).max)
      end

      def version_row(version)
        [
          version.id.to_s,
          version.format_type,
          version.output_mode,
          version.file_count&.to_s || '-',
          version.pg_version,
          version.content_hash[0, 8],
          version.created_at.strftime('%Y-%m-%d %H:%M:%S'),
          version.formatted_size
        ]
      end

      def skipped_lines(result)
        [
          '',
          'No schema changes detected',
          "  Current schema matches version ##{result.version_id}",
          "  Hash: #{result.hash}",
          '  No new version stored'
        ]
      end

      def stored_lines(version)
        ['', "Stored schema version ##{version.id}", *version_lines(version), "  Hash: #{version.content_hash}"]
      end

      def version_lines(version)
        [
          "  Format: #{version.format_type}",
          "  Mode: #{version.output_mode}",
          ("  Files: #{version.file_count}" if version.multi_file?),
          "  Database: #{version.pg_version}",
          "  Size: #{version.formatted_size}"
        ].compact
      end

      def confirmation_message(version, db_config)
        "db:schema:restore replaces the schema of database #{db_config.database}: it drops every table and all data, " \
          "the stored schema versions included, then loads version #{version.id}.\n" \
          "Run it again with CONFIRM=1 to proceed: CONFIRM=1 rails db:schema:restore[#{version.id}]"
      end
    end
  end
end
