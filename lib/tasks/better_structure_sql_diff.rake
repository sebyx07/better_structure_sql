# frozen_string_literal: true

# Loading the file again would add every action a second time
return if Rake::Task.tasks.any? { |task| task.actions.any? { |action| action.source_location&.first == __FILE__ } }

require 'better_structure_sql/schema_diff/tasks'

tasks = BetterStructureSql::SchemaDiff::Tasks

# Only a difference ends the rake run: tasks given after this one still get their turn
finish = lambda do |(lines, status)|
  puts lines
  exit status unless status.zero?
end

namespace :db do
  namespace :schema do
    desc 'Compare the committed schema with the database, changing neither (for CI). Exit status: 0 same, 1 drift, 2 could not compare'
    task verify: :environment do
      finish.call(tasks.verify)
    end

    # As db:schema:dump_better:<name>: one task per database, only when there are several
    BetterStructureSql::Tasks.database_names.each do |name|
      namespace :verify do
        desc "Compare the committed schema of the #{name} database with the database. Exit status: 0 same, 1 drift, 2 could not compare"
        task name => :load_config do
          finish.call(tasks.verify(name))
        end
      end
    end

    desc 'Compare two stored schema versions (default: the two latest SQL ones), or one with the database: ' \
         'db:schema:diff[3,5], db:schema:diff[3,current]. Exit status: 0 same, 1 different, 2 could not compare'
    task :diff, %i[from to] => :environment do |_task, args|
      finish.call(tasks.diff(args[:from], args[:to]))
    end

    desc 'List the stored schema versions in which an object changed: db:schema:history[users], db:schema:history[users,table]. ' \
         'Exit status: 0 found, 2 no such object, no versions or no database'
    task :history, %i[object type] => :environment do |_task, args|
      finish.call(tasks.history(args[:object], args[:type]))
    end
  end
end
