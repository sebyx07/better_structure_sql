# frozen_string_literal: true

require 'rails/generators'
require 'rails/generators/active_record'

module BetterStructureSql
  module Generators
    # Rails generator for creating schema_versions table migration
    class MigrationGenerator < Rails::Generators::Base
      include ActiveRecord::Generators::Migration

      source_root File.expand_path('templates', __dir__)

      desc 'Creates migration for BetterStructureSql schema versions table'

      # Creates migration file for schema_versions table; rails destroy removes it unless it was edited
      #
      # @return [void]
      def create_migration_file
        edited = edited_migration if behavior == :revoke
        return say_status(:keep, "#{relative_to_original_destination_root(edited)} (edited)", :yellow) if edited

        migration_template(
          'migration.rb.erb',
          File.join(db_migrate_path, 'create_better_structure_sql_schema_versions.rb'),
          migration_version:
        )
      end

      private

      # @return [String, nil] Path of the migration if it differs from what this generator writes with any Rails version
      def edited_migration
        path = self.class.migration_exists?(File.expand_path(db_migrate_path, destination_root), 'create_better_structure_sql_schema_versions')
        return unless path

        written = ERB.new(File.read(File.join(self.class.source_root, 'migration.rb.erb')), trim_mode: '-').result(binding)
        path unless [written, File.read(path)].map { |source| source.sub(/Migration\[[\d.]+\]/, '') }.uniq.one?
      end

      def migration_version
        "[#{ActiveRecord::VERSION::MAJOR}.#{ActiveRecord::VERSION::MINOR}]"
      end
    end
  end
end
