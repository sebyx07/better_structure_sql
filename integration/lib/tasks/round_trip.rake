# frozen_string_literal: true

require_relative 'round_trip'

namespace :bss do
  desc 'Dump development, load the dump into the emptied test database, dump again and compare, in every layout'
  task round_trip: :environment do
    # Compares the databases the way the gem's own round-trip spec does
    require_relative '../../../spec/support/postgresql_catalog'

    RoundTrip.check_app! { |connection| PostgresqlCatalog.fingerprint(connection).join("\n") }
  end
end
