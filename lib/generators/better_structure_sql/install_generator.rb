# frozen_string_literal: true

require 'rails/generators/base'
require_relative 'migration_generator'

module BetterStructureSql
  module Generators
    # Rails generator for installing BetterStructureSql
    #
    # Creates the initializer and, with --schema-versions, the migration for the
    # schema versions table. Running it again changes nothing that exists.
    class InstallGenerator < Rails::Generators::Base
      INITIALIZER = 'config/initializers/better_structure_sql.rb'
      ENABLE_SCHEMA_VERSIONS = 'config.enable_schema_versions = true'

      source_root File.expand_path('templates', __dir__)

      desc 'Creates the BetterStructureSql initializer: Rails then dumps and loads its schema with this gem'

      class_option :schema_versions,
                   type: :boolean,
                   default: false,
                   desc: 'Also store schema versions in the database: creates the migration for their table'

      # An initializer that exists holds the application's choices: keep it, --force replaces it
      #
      # @return [void]
      def create_initializer
        return say_status(:keep, "#{INITIALIZER} (edited)", :yellow) if behavior == :revoke && edited_initializer?

        copy_file 'better_structure_sql.rb', INITIALIZER, skip: true
      end

      # @return [void]
      def create_schema_versions
        return unless options[:schema_versions]

        invoke MigrationGenerator, [], skip: true
        enable_schema_versions if behavior == :invoke && !options[:pretend]
      end

      # @return [void]
      def show_next_steps
        return unless behavior == :invoke

        say "\nNext:"
        say '  bin/rails db:migrate       # migrates, then writes the schema dump'
        say '  bin/rails db:test:prepare  # loads that dump into the test database'
        # An edited initializer may leave the schema to Rails, or name db/schema.rb itself
        return if edited_initializer? || !File.exist?(File.join(destination_root, 'db/schema.rb'))

        say "\nWith replace_default_dump on, Rails no longer reads db/schema.rb: delete it once both commands pass."
      end

      private

      # @return [Boolean] Whether the initializer is another one than this generator writes, with or without --schema-versions
      def edited_initializer?
        initializer = File.join(destination_root, INITIALIZER)
        template = File.read(File.join(self.class.source_root, 'better_structure_sql.rb'))
        written = [template, template.sub("# #{ENABLE_SCHEMA_VERSIONS}", ENABLE_SCHEMA_VERSIONS)]
        File.exist?(initializer) && written.exclude?(File.read(initializer))
      end

      # An initializer that was kept may be written in any way: change only the line of the template
      def enable_schema_versions
        source = File.read(File.join(destination_root, INITIALIZER))
        return if source.match?(/^\s*\w+\.enable_schema_versions\s*=\s*+(?!false\b)/)
        return uncomment_lines(INITIALIZER, ENABLE_SCHEMA_VERSIONS) if source.include?("# #{ENABLE_SCHEMA_VERSIONS}")

        say "\nSchema versions are still off. Set this in #{INITIALIZER}:\n  #{ENABLE_SCHEMA_VERSIONS}", :yellow
      end
    end
  end
end
