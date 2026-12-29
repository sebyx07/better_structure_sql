# frozen_string_literal: true

# Loading the file again (Rails.application.load_tasks in two test files) would add every action a second time
return if Rake::Task.tasks.any? { |task| task.actions.any? { |action| action.source_location&.first == __FILE__ } }

require 'better_structure_sql/tasks'

tasks = BetterStructureSql::Tasks

namespace :db do
  namespace :schema do
    desc 'Dump the database schema to config.output_path (db/structure.sql) using BetterStructureSql'
    task dump_better: :environment do
      puts tasks.dump_schema
    end

    desc 'Load the database schema from config.output_path, a file or a directory (BetterStructureSql format)'
    task load_better: %i[load_config check_protected_environments] do
      puts tasks.load_schema
    end

    # As Rails does for its own db:schema:dump:<name>: one task per database, only when there are several
    tasks.database_names.each do |name|
      namespace :dump_better do
        desc "Dump the schema of the #{name} database using BetterStructureSql"
        task name => :load_config do
          puts tasks.dump_database(name)
        end
      end

      namespace :load_better do
        desc "Load the schema of the #{name} database (BetterStructureSql format)"
        task name => %i[load_config check_protected_environments] do
          puts tasks.load_database(name)
        end
      end
    end

    desc 'Store the dump at config.output_path as a schema version in the database (dump first)'
    task store: :environment do
      puts tasks.store_version
    end

    desc 'List all stored schema versions (FORMAT=json for a JSON array)'
    task versions: :environment do
      puts tasks.list_versions(format: ENV.fetch('FORMAT', nil))
    end

    desc 'Delete the oldest stored schema versions, beyond config.schema_versions_limit'
    task cleanup: :environment do
      puts tasks.delete_old_versions
    end

    desc 'Replace the database schema with a stored version (drops all data; needs CONFIRM=1)'
    task :restore, [:version_id] => %i[environment check_protected_environments] do |_task, args|
      puts tasks.restore_version(args[:version_id] || ENV.fetch('VERSION_ID', nil), confirmed: ENV['CONFIRM'] == '1')
    end
  end
end
