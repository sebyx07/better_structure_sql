# frozen_string_literal: true

require 'active_record'
require 'active_support/core_ext/string/filters' # squish, used by every adapter
require 'active_support/core_ext/numeric/bytes'
require_relative 'better_structure_sql/version'
require_relative 'better_structure_sql/errors'
require_relative 'better_structure_sql/adapters/base_adapter'
require_relative 'better_structure_sql/adapters/registry'
require_relative 'better_structure_sql/configuration'
require_relative 'better_structure_sql/instrumentation'
require_relative 'better_structure_sql/dependency_resolver'
require_relative 'better_structure_sql/creation_order'
require_relative 'better_structure_sql/detached_parts'
require_relative 'better_structure_sql/introspection'
require_relative 'better_structure_sql/generators/base'
require_relative 'better_structure_sql/generators/extension_generator'
require_relative 'better_structure_sql/generators/type_generator'
require_relative 'better_structure_sql/generators/sequence_generator'
require_relative 'better_structure_sql/generators/table_generator'
require_relative 'better_structure_sql/generators/table_part_generator'
require_relative 'better_structure_sql/generators/index_generator'
require_relative 'better_structure_sql/generators/foreign_key_generator'
require_relative 'better_structure_sql/generators/view_generator'
require_relative 'better_structure_sql/generators/materialized_view_generator'
require_relative 'better_structure_sql/generators/function_generator'
require_relative 'better_structure_sql/generators/trigger_generator'
require_relative 'better_structure_sql/generators/domain_generator'
require_relative 'better_structure_sql/generators/comment_generator'
require_relative 'better_structure_sql/generators/collation_generator'
require_relative 'better_structure_sql/generators/text_search_generator'
require_relative 'better_structure_sql/generators/statistics_generator'
require_relative 'better_structure_sql/generators/table_setting_generator'
require_relative 'better_structure_sql/generators/rule_generator'
require_relative 'better_structure_sql/generators/policy_generator'
require_relative 'better_structure_sql/generators/event_generator'
require_relative 'better_structure_sql/database_version'
require_relative 'better_structure_sql/pg_version'
require_relative 'better_structure_sql/store_result'
require_relative 'better_structure_sql/schema_versions'
require_relative 'better_structure_sql/file_writer'
require_relative 'better_structure_sql/manifest_generator'
require_relative 'better_structure_sql/zip_generator'
require_relative 'better_structure_sql/sql_lexer'
require_relative 'better_structure_sql/schema_loader'
require_relative 'better_structure_sql/section'
require_relative 'better_structure_sql/section_builder'
require_relative 'better_structure_sql/migration_patch'
require_relative 'better_structure_sql/dumper'
require_relative 'better_structure_sql/schema_diff'
require_relative 'better_structure_sql/schema_history'
require_relative 'better_structure_sql/doctor'
require_relative 'better_structure_sql/schema_map'
require_relative 'better_structure_sql/railtie' if defined?(Rails::Railtie)
require_relative 'better_structure_sql/engine' if defined?(Rails::Engine)

# BetterStructureSql - Clean PostgreSQL schema dumps for Rails applications
#
# Replaces noisy structure.sql files with deterministic, maintainable output
# using pure Ruby database introspection. Supports PostgreSQL, MySQL, and SQLite.
module BetterStructureSql
  # A model: requiring it here would load ActiveRecord::Base while Bundler requires the gem, and
  # Rails would then ignore the config.active_record settings of the application's initializers
  autoload :SchemaVersion, File.expand_path('better_structure_sql/schema_version', __dir__)

  class << self
    attr_writer :configuration

    # Returns the current configuration instance
    #
    # @return [Configuration] The configuration object
    def configuration
      @configuration ||= Configuration.new
    end

    # Configures BetterStructureSql with a block
    #
    # @yield [Configuration] The configuration object
    # @example
    #   BetterStructureSql.configure do |config|
    #     config.output_path = 'db/structure'
    #     config.include_extensions = true
    #   end
    def configure
      yield(configuration)
    end

    # Resets configuration to default values
    #
    # @return [Configuration] A new configuration instance
    def reset_configuration
      @configuration = Configuration.new
    end

    # Connection of a model, held by the current thread
    #
    # Everything in the gem that needs a connection asks here: Rails 7.2 replaced Model.connection
    # with lease_connection, and an application can make the old name warn or raise
    # (config.active_record.permanent_connection_checkout).
    #
    # @param model [Class] ActiveRecord::Base, or a model connected to another database
    # @return [ActiveRecord::ConnectionAdapters::AbstractAdapter]
    def connection(model = ActiveRecord::Base)
      model.respond_to?(:lease_connection) ? model.lease_connection : model.connection
    end
  end
end
