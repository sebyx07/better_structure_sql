# frozen_string_literal: true

require 'rails/railtie'

module BetterStructureSql
  # Rails integration: points Rails' own schema tasks at BetterStructureSql, as the configuration asks
  #
  # The gem's rake tasks are not listed here: {Engine} loads lib/tasks, as every Rails engine does.
  class Railtie < Rails::Railtie
    railtie_name :better_structure_sql

    # Runs after config/initializers, where the application configures the gem,
    # and before a rake task or a test helper touches the schema
    initializer 'better_structure_sql.extend_rails' do
      config.after_initialize { |app| Railtie.extend_rails(app) }
    end

    # @param app [Rails::Application]
    # @return [void]
    def self.extend_rails(app)
      MigrationPatch.apply!

      config = BetterStructureSql.configuration
      # schema.rb stays with Rails; versions of it can still be stored
      return if config.output_path.end_with?('.rb')
      return unless config.replace_default_dump || config.replace_default_load

      tasks = ActiveRecord::Tasks::DatabaseTasks.singleton_class
      if config.replace_default_dump
        # Rails has already copied app.config into ActiveRecord, so set both
        app.config.active_record.schema_format = :sql
        ActiveRecord.schema_format = :sql
        tasks.prepend(DatabaseTasksExtension)
      end
      tasks.prepend(DatabaseTasksLoadExtension) if config.replace_default_load
      # Last, so Rails calls it first and the others receive the resolved format
      tasks.prepend(DatabaseTasksPathExtension)
      watch_schema(app.config, Rails.root.join(config.output_path).to_s)
    end

    # Rails reloads the models of a running server when db/structure.sql changes; do the same for output_path
    #
    # Rails' FileUpdateChecker looks at everything watched on every request, and a schema directory can hold
    # thousands of files. Its header and section directories are enough: FileWriter replaces a changed file, which
    # updates the mtime of its directory. EventedFileUpdateChecker hears of files only, and looks at nothing until then.
    def self.watch_schema(app_config, path)
      return app_config.watchable_files << path if FileWriter.new.detect_output_mode(path) == :single_file
      return app_config.watchable_dirs[path] = [:sql] unless app_config.file_watcher <= ActiveSupport::FileUpdateChecker

      watched = [FileWriter::HEADER_FILENAME, *FileWriter::SECTION_DIRECTORIES.values.uniq]
      app_config.watchable_files.concat(watched.map { |name| File.join(path, name) })
    end
    private_class_method :watch_schema

    # Decides where the schema of a database lives and in which format
    #
    # replace_default_dump sets schema_format to :sql, which Rails applies to every
    # database. One other than the primary that has only a Ruby schema file keeps it:
    # the Solid gems install db/cache_schema.rb, db/queue_schema.rb and
    # db/cable_schema.rb without any migration, so a database that ignores its file
    # stays empty. SCHEMA_FORMAT=sql, or schema_format: sql in config/database.yml,
    # switches such a database to SQL.
    module DatabaseTasksPathExtension
      # @param db_config [ActiveRecord::DatabaseConfigurations::DatabaseConfig] Database configuration
      # @param format [Symbol, String, nil] Schema format (:sql or :ruby), nil for the database's default
      # @return [Pathname, String, nil] output_path for the primary database's SQL schema, else the path Rails derives
      def schema_dump_path(db_config, format = nil)
        format = requested_schema_format(db_config, format)
        path = super
        return path if path.nil? || format != :sql || ENV['SCHEMA']
        return Rails.root.join(BetterStructureSql.configuration.output_path) if db_config.primary?
        return path if ENV['SCHEMA_FORMAT'] || db_config.configuration_hash.key?(:schema_format) || File.exist?(path)

        ruby_path = super(db_config, :ruby)
        File.exist?(ruby_path) ? ruby_path : path
      end

      # @param db_config [ActiveRecord::DatabaseConfigurations::DatabaseConfig] Database configuration
      # @param format [Symbol, String, nil] Schema format, nil for the database's default
      # @param file [String, Pathname, nil] Schema file or directory, nil for the database's own
      # @return [void]
      def load_schema(db_config, format = nil, file = nil)
        own_file = schema_dump_path(db_config, format)
        file ||= own_file
        # Rails itself asks for :sql with the Ruby schema of a database, to fill those of parallel tests
        format = schema_format_of(file, db_config, format) if format.nil? || file.to_s == own_file.to_s
        super(db_config, format.to_sym, file)
      end

      # @param db_config [ActiveRecord::DatabaseConfigurations::DatabaseConfig] Database configuration
      # @param format [Symbol, String, nil] Schema format, nil for the database's default
      # @return [void]
      def dump_schema(db_config, format = nil)
        super(db_config, schema_format_of(schema_dump_path(db_config, format), db_config, format))
      end

      private

      # A file named in SCHEMA has the format asked for, whatever its name, as in Rails
      def schema_format_of(path, db_config, format)
        return requested_schema_format(db_config, format) if ENV['SCHEMA']

        path.to_s.end_with?('.rb') ? :ruby : requested_schema_format(db_config, format)
      end

      # Later Rails versions have a default per database, earlier ones a single one
      def requested_schema_format(db_config, format)
        format ||= db_config.respond_to?(:schema_format) ? db_config.schema_format : ActiveRecord.schema_format
        format.to_sym
      end
    end

    # Dumps SQL schemas with {Dumper} instead of the database's command line client
    module DatabaseTasksExtension
      # Each database is dumped through its own connection into its own path
      #
      # @param db_config [ActiveRecord::DatabaseConfigurations::DatabaseConfig] Database configuration
      # @param format [Symbol] Schema format, resolved by {DatabaseTasksPathExtension}
      # @return [void]
      def dump_schema(db_config, format)
        return super unless format == :sql && db_config.schema_dump(format)

        config = dump_configuration(db_config, schema_dump_path(db_config, format))
        with_temporary_connection(db_config) do |connection|
          # Storing a version is a task of its own, db:schema:store
          Dumper.new(config, connection).dump(store_version: false)
        end
      end

      private

      def dump_configuration(db_config, path)
        BetterStructureSql.configuration.dup.tap do |config|
          config.output_path = path
          # config.adapter describes the primary database; another one may run on another server
          config.adapter = :auto unless db_config.primary?
        end
      end
    end

    # Loads SQL schemas, a file or a directory, with {SchemaLoader}
    module DatabaseTasksLoadExtension
      # Rails calls this from load_schema, then records the environment and schema checksum itself
      #
      # @param configuration [ActiveRecord::DatabaseConfigurations::DatabaseConfig, Symbol, Hash, String] Database to load into
      # @param path [String, Pathname] Schema file or directory
      # @return [void]
      def structure_load(configuration, path, *)
        load_sql_schema(configuration, path) # from MigrationPatch::DatabaseTasksPatch, which is always applied
      end
    end
  end
end
