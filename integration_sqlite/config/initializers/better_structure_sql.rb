# frozen_string_literal: true

# What this app changes from the gem's defaults; docs/configuration.md lists every setting.
# Object types SQLite does not have (functions, sequences, ...) need no switch.
BetterStructureSql.configure do |config|
  # One directory per section, with the default file_layout, :chunked. integration/ has :per_object
  config.output_path = 'db/structure'

  # rake db:migrate and db:schema:dump, db:prepare and db:schema:load: through the gem, not the sqlite3 client
  config.replace_default_dump = true
  config.replace_default_load = true

  # Versions for the web UI: rake db:schema:store
  config.enable_schema_versions = !Rails.env.test?
end
