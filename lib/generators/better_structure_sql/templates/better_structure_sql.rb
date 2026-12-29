# frozen_string_literal: true

# A commented line shows an option you can change. Every option, with its default:
# https://github.com/sebyx07/better_structure_sql/blob/main/docs/configuration.md
BetterStructureSql.configure do |config|
  # Rails tasks. Both true: db:migrate, db:prepare, db:schema:dump, db:schema:load and
  # the test database use this gem. Both false: only db:schema:dump_better and load_better do.
  config.replace_default_dump = true # also sets config.active_record.schema_format = :sql
  config.replace_default_load = true

  # Output. A path without an extension is a directory, split by object type.
  config.output_path = 'db/structure.sql' # or 'db/schema'
  # In a directory :per_object writes one file per table, view, function; :chunked writes few large
  # files, and the two limits belong to it. No effect while output_path is one file.
  config.file_layout = :per_object
  # config.max_lines_per_file = 1000 # :chunked
  # config.overflow_threshold = 1.5 # :chunked, a file may reach 1.5 times that

  # Contents. Everything the database supports is dumped; false leaves a kind out.
  # config.include_comments = false
  # config.include_functions = false # and procedures
  # config.include_triggers = false
  # config.include_views = false
  # config.include_events = false # MySQL
  # config.include_custom_types = false # PostgreSQL, as are the options below
  # config.include_domains = false
  # config.include_extensions = false
  # config.include_materialized_views = false
  # config.include_policies = false # row level security
  # config.include_rules = false
  # config.include_sequences = false # and MariaDB

  # Schema versions, stored in the database by db:schema:store. They need a table:
  # bin/rails generate better_structure_sql:migration
  # config.enable_schema_versions = true
  # config.schema_versions_limit = 50 # 0 keeps every version
end

# Web UI for the stored versions. It shows the whole schema, so outside development and
# test it answers 403 until you say who may see it, here or in the routes that mount it:
# BetterStructureSql::Engine.authenticate_with { |controller| controller.request.env['warden']&.user&.admin? }
# BetterStructureSql::Engine.authentication_handled_by_routes!
