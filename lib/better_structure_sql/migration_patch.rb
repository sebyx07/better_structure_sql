# frozen_string_literal: true

module BetterStructureSql
  # Patches ActiveRecord so a multi-file schema directory works where Rails expects a file
  module MigrationPatch
    # Keeps the test schema current for a schema directory Rails does not know about
    #
    # With replace_default_dump or replace_default_load on, Rails resolves the
    # directory itself (schema_dump_path) and its own maintain_test_schema! works
    # unchanged. Otherwise Rails looks at db/structure.sql, so the directory at
    # config.output_path is loaded here, through the same Rails calls.
    module MaintainTestSchemaPatch
      # Reloads the test database when the schema directory changed, then fails on pending migrations
      #
      # Reloading erases the database, so this is limited to what db:test:prepare would erase:
      # the primary database of the test environment, once Rails has checked that it is no other
      # environment's. A test helper loaded with RAILS_ENV=development gets Rails' own behavior.
      #
      # @return [void]
      # @raise [ActiveRecord::ProtectedEnvironmentError, ActiveRecord::EnvironmentMismatchError]
      #   If the database was last used by another environment
      def maintain_test_schema!
        db_config = test_database if Rails.env.test? && ActiveRecord.maintain_test_schema && unmanaged_schema_directory?
        return super unless db_config

        with_connection_to(db_config) { load_schema_directory(ActiveRecord::Tasks::DatabaseTasks, db_config) }
        check_pending_migrations
      end

      private

      # Not the connected database, which can be any. nil with database_tasks: false: Rails never erases that one.
      def test_database
        ActiveRecord::Base.configurations.configs_for(env_name: Rails.env).find(&:primary?)
      end

      def unmanaged_schema_directory?
        config = BetterStructureSql.configuration
        return false if config.replace_default_dump || config.replace_default_load

        ActiveRecord.schema_format == :sql && File.directory?(schema_directory)
      end

      def schema_directory
        Rails.root.join(BetterStructureSql.configuration.output_path).to_s
      end

      # Rails looks at a database and erases it over the connections of the process. Those to another
      # database are kept out of it: that one may be in memory, or have an open transaction.
      def with_connection_to(db_config)
        return yield if ActiveRecord::Base.connection_db_config.configuration_hash == db_config.configuration_hash

        handler = ActiveRecord::Base.connection_handler
        begin
          ActiveRecord::Base.connection_handler = ActiveRecord::ConnectionAdapters::ConnectionHandler.new
          ActiveRecord::Base.establish_connection(db_config)
          yield
        ensure
          ActiveRecord::Base.connection_handler.clear_all_connections!(:all)
          ActiveRecord::Base.connection_handler = handler
        end
      end

      # load_schema records the environment and the schema checksum in ar_internal_metadata
      def load_schema_directory(tasks, db_config)
        return if tasks.schema_up_to_date?(db_config, :sql, schema_directory)

        # Before the database is erased, not when it is time to load
        tasks.check_schema_file(schema_directory)
        tasks.check_protected_environments!(Rails.env)
        begin
          tasks.purge(db_config)
        ensure
          # A purge on PostgreSQL leaves the process connected to the maintenance database
          ActiveRecord::Base.establish_connection(db_config)
        end
        tasks.load_schema(db_config, :sql, schema_directory)
      end
    end

    # Lets the schema tasks of Rails work on a directory
    module DatabaseTasksPatch
      # A directory needs SQL files in it to count as a schema
      # @param filename [String, Pathname] Path to schema file or directory
      # @return [void]
      def check_schema_file(filename)
        return super unless File.directory?(filename)
        return if SchemaLoader.sql_files(filename).any?

        # db:migrate loads whatever exists at the schema path into an empty database, so the directory has to go first
        Kernel.abort "#{filename} contains no SQL files. If it is empty, delete it and run `bin/rails db:migrate` to create it again. " \
                     'If it holds anything else, set config.output_path to a directory of its own.'
      end

      # Loads a schema directory with SchemaLoader: the database's command line client only loads a file
      # @param configuration [ActiveRecord::DatabaseConfigurations::DatabaseConfig, Symbol, Hash, String] Database to load into
      # @param filename [String, Pathname] Schema file or directory
      # @return [void]
      def structure_load(configuration, filename, *)
        return super unless File.directory?(filename)

        load_sql_schema(configuration, filename)
      end

      private

      # SchemaLoader loads into the connected database, which need not be the one Rails names
      def load_sql_schema(configuration, path)
        with_temporary_connection(resolve_configuration(configuration)) { SchemaLoader.new.load(path, format: :sql) }
      end

      # The checksum Rails records to tell whether a database matches its schema
      def schema_sha1(file)
        return super unless File.directory?(file)

        SchemaLoader.schema_sha1(file)
      end
    end

    # Applies the patches; applying them again changes nothing
    # @return [void]
    def self.apply!
      ActiveRecord::Migration.singleton_class.prepend(MaintainTestSchemaPatch)
      ActiveRecord::Tasks::DatabaseTasks.singleton_class.prepend(DatabaseTasksPatch)
    end
  end
end
