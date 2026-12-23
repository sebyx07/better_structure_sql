# frozen_string_literal: true

require_relative '../../../integration/lib/tasks/round_trip'

namespace :bss do
  desc 'Dump development, load the dump into the emptied test database, dump again and compare, in every layout'
  task round_trip: :environment do
    # Every object's SQL exactly as SQLite stores it, then the applied migrations: a dump that
    # lost them would leave every migration pending
    RoundTrip.check_app! do |connection|
      objects = connection.select_values(<<~SQL.squish)
        SELECT sql FROM sqlite_master
        WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite_%'
        ORDER BY type, name
      SQL
      versions = connection.select_values('SELECT version FROM schema_migrations ORDER BY version')
      [*objects, "-- schema_migrations: #{versions.join(', ')}"].join(";\n\n")
    end
  end
end
