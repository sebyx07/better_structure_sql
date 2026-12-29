# frozen_string_literal: true

# Loading the file again would add the action a second time
return if Rake::Task.tasks.any? { |task| task.actions.any? { |action| action.source_location&.first == __FILE__ } }

namespace :db do
  namespace :schema do
    desc 'Print a compact Markdown map of the schema: tables, keys, relations, diagram (TABLES=users,orders for a part, OUT=file to write)'
    task map: :environment do
      map = BetterStructureSql::SchemaMap.new(tables: ENV.fetch('TABLES', '').split(',').map(&:strip)).to_s

      if ENV['OUT'].present?
        file = Rails.root.join(ENV['OUT'])
        file.dirname.mkpath
        file.write(map)
        puts "Schema map written to #{ENV['OUT']}"
      else
        puts map
      end
    rescue BetterStructureSql::Error, SystemCallError => e
      abort "Error mapping the schema: #{e.message}"
    end
  end
end
