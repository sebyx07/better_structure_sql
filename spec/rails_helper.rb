# frozen_string_literal: true

# This file is for specs that need Rails (controllers, views, integration tests)
ENV['RAILS_ENV'] ||= 'test'

require 'spec_helper'
require 'rails'
require 'action_controller/railtie'
require 'active_record/railtie'
require 'rspec/rails'
require 'rails-controller-testing'
require 'database_cleaner/active_record'
require 'factory_bot_rails'
require_relative 'support/prepared_database'

# Minimal Rails app for testing
module Dummy
  class Application < Rails::Application
    # The gem's root (config/database.yml, app/views, spec/factories). First:
    # config.paths is built from the root on first access.
    config.root = File.expand_path('..', __dir__)
    # That root's config/routes.rb is the engine's (loaded below, once the engine
    # exists), not this app's. Rails < 8.0 draws an app's routes during
    # initialize!, before BetterStructureSql::Engine is defined.
    config.paths['config/routes.rb'] = []
    config.load_defaults Rails::VERSION::STRING.to_f
    config.eager_load = false
    config.secret_key_base = 'test'
    # Nobody reads log/test.log, and writing every query to it costs time and hundreds of megabytes
    config.logger = ActiveSupport::Logger.new(nil)
    config.hosts.clear if config.respond_to?(:hosts)
    config.active_record.check_schema_cache_dump_version = false
  end
end

# Initialize the app. Defining the class already made its instance Rails.application;
# assigning `Dummy::Application.new` instead would leave Rails.application a second,
# unconfigured instance (no secret_key_base, so any request made while Rails.env is
# stubbed to production raised, depending on spec order).
Dummy::Application.initialize!

# Load engine
require_relative '../lib/better_structure_sql/engine'

# Load helpers first (before controllers that may reference them)
Dir[File.expand_path('../app/helpers/**/*.rb', __dir__)].each { |f| require f }

# Load engine controllers, models, and routes
Dir[File.expand_path('../app/controllers/**/*.rb', __dir__)].each { |f| require f }
Dir[File.expand_path('../app/models/**/*.rb', __dir__)].each { |f| require f }
require_relative '../config/routes'

# The migration of the schema versions table, as the generator installs it: CreateBetterStructureSqlSchemaVersions
migration_template = File.expand_path('../lib/generators/better_structure_sql/templates/migration.rb.erb', __dir__)
migration_source = ERB.new(File.read(migration_template)).result_with_hash(migration_version: "[#{ActiveRecord::Migration.current_version}]")
Object.class_eval(migration_source, migration_template)

# The tables Rails keeps in every database, and the schema versions table
def create_suite_tables(database)
  ActiveRecord::Base.establish_connection(database)
  ActiveRecord::Migration.verbose = false
  ActiveRecord::Schema.define do
    drop_table :better_structure_sql_schema_versions, if_exists: true
    CreateBetterStructureSqlSchemaVersions.migrate(:up)
  end
end

RSpec.configure do |config|
  # Include FactoryBot methods
  config.include FactoryBot::Syntax::Methods

  config.use_transactional_fixtures = false
  config.infer_spec_type_from_file_location!
  config.filter_rails_from_backtrace!

  # The first connection of the process. bin/parallel-rspec loads the specs once and forks its workers from
  # there, each with a DATABASE_URL of its own: nothing may connect while the specs are loaded.
  worker_database = nil
  config.before(:suite) do
    # Read again, with the DATABASE_URL of this process
    ActiveRecord::Base.configurations = Rails.application.config.database_configuration
    settings = ActiveRecord::Base.configurations.find_db_config('test').configuration_hash
    if ENV['BSS_TEST_WORKER']
      PreparedDatabase.create(settings, settings[:database], name: 'worker', version: migration_source + File.read(__FILE__)) do |template|
        create_suite_tables(template)
        ActiveRecord::Base.remove_connection
      end
      worker_database = settings
      ActiveRecord::Base.establish_connection(:test)
    else
      # DATABASE_URL may name the database of an application. Rails recorded there which environment it belongs to
      ActiveRecord::Tasks::DatabaseTasks.check_protected_environments!('test')
      create_suite_tables(:test)
    end
  end

  config.after(:suite) do
    # Not the connected one: when the migration fails, that is the template the workers share
    next unless worker_database

    ActiveRecord::Base.remove_connection
    PreparedDatabase.drop(worker_database, worker_database[:database])
  end

  # Every example runs in a transaction that is rolled back, controller specs included:
  # they call the controller in this thread, on this connection.
  DatabaseCleaner.strategy = :transaction
  config.before { DatabaseCleaner.start }
  config.after { DatabaseCleaner.clean }
end
