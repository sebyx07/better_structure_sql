# frozen_string_literal: true

# Writes site/src/samples: one small schema as Rails dumps it with pg_dump, and as this gem does.
# Run it after a change of the PostgreSQL output, from the repository root, with the database of bin/setup:
#
#   bundle exec ruby -Ilib site/scripts/samples.rb
#
# DATABASE_URL and PG_DUMP (a command that writes a dump to standard output) select another server.

require 'rails'
require 'active_record'
require 'better_structure_sql'

DATABASE = 'bss_site_sample'
SAMPLES = Pathname.new(__dir__).join('../src/samples').expand_path
SERVER_URL = ENV.fetch('DATABASE_URL', 'postgresql://postgres:postgres@127.0.0.1:55432/postgres')
PG_DUMP = ENV.fetch('PG_DUMP', 'docker exec bss-pg pg_dump -U postgres')

# The dumper writes relative to Rails.root
Rails.define_singleton_method(:root) { SAMPLES }

# Points ActiveRecord at a database of the server
def connect(database)
  ActiveRecord::Base.establish_connection(URI(SERVER_URL).tap { |url| url.path = "/#{database}" }.to_s)
  ActiveRecord::Base.connection
end

connect('postgres').then do |server|
  server.drop_database(DATABASE)
  server.create_database(DATABASE)
end
connection = connect(DATABASE)

ActiveRecord::Migration.suppress_messages do
  connection.create_table(:accounts) do |t|
    t.string :email, null: false, index: { unique: true }
    t.timestamps
  end
  connection.create_table(:invoices) do |t|
    t.references :account, null: false, foreign_key: true
    t.string :status, null: false, default: 'draft'
    t.decimal :total, precision: 12, scale: 2
    t.timestamps
  end
end

config = BetterStructureSql::Configuration.new
config.output_path = 'better_structure_sql.sql'
BetterStructureSql::Dumper.new(config, connection).dump(store_version: false)

# The flags and the clean-up of ActiveRecord::Tasks::PostgreSQLDatabaseTasks#structure_dump
rails_dump = SAMPLES.join('pg_dump.sql')
rails_dump.write(IO.popen([*PG_DUMP.split, '--schema-only', '--no-privileges', '--no-owner', DATABASE], &:read))
ActiveRecord::Tasks::PostgreSQLDatabaseTasks.allocate.send(:remove_sql_header_comments, rails_dump.to_s)
rails_dump.write("#{rails_dump.read}SET search_path TO #{connection.schema_search_path};\n\n")

connect('postgres').drop_database(DATABASE)
