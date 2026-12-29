# frozen_string_literal: true

# What this app changes from the gem's defaults; docs/configuration.md lists every setting.
BetterStructureSql.configure do |config|
  # db/schema/, one directory per section. MULTI_FILE_SCHEMA=false: one file, db/structure.sql.
  default_path = ENV['MULTI_FILE_SCHEMA'] == 'false' ? 'db/structure.sql' : 'db/schema'
  config.output_path = Rails.root.join(ENV.fetch('SCHEMA_OUTPUT_PATH', default_path))
  # As the installer sets it. integration_sqlite/ and integration_mysql/ keep the default, :chunked
  config.file_layout = :per_object
  config.search_path = 'public'

  # INCLUDE_COMMENTS=false, INCLUDE_TRIGGERS=false, ...: leave one kind of object out
  ENV.each { |name, value| config.public_send(:"#{name.downcase}=", value == 'true') if name.start_with?('INCLUDE_') }

  # rails db:migrate and db:schema:dump, db:prepare and db:schema:load: through the gem, not pg_dump and psql
  config.replace_default_dump = ENV['REPLACE_DEFAULT_DUMP'] != 'false'
  config.replace_default_load = ENV['REPLACE_DEFAULT_LOAD'] != 'false'

  # Versions for the web UI: rails db:schema:store
  config.enable_schema_versions = !Rails.env.test?
end
