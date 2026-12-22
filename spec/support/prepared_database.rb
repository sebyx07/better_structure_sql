# frozen_string_literal: true

require 'digest'

# PostgreSQL databases with a setup that runs once per server. The first caller runs the setup in a template
# database; every other one, in any process and any later run, gets a clone of it. With the round-trip
# fixtures a clone takes about a tenth of the time.
module PreparedDatabase
  # Creates the database, or replaces it
  #
  # @param config [Hash] connection settings of any database on the server
  # @param database [String] name of the database to create
  # @param name [String] name of the setup, part of the template's name
  # @param version [String] everything the setup depends on. Another version replaces the template.
  # @yieldparam config [Hash] connection settings of the empty template. The block closes its connections.
  # @return [void]
  def self.create(config, database, name:, version:, &)
    template = "bss_template_#{name}_#{Digest::MD5.hexdigest(version)[0, 12]}"
    connect(config.merge(database: 'postgres')) do |server|
      # One process at a time builds the template. The lock goes with the connection.
      server.execute("SELECT pg_advisory_lock(hashtext('bss_template'))")
      build(server, config, template, name, &) unless exists?(server, template)
      drop_database(server, database)
      server.execute("CREATE DATABASE #{server.quote_table_name(database)} TEMPLATE #{template}")
    end
  end

  # @return [void]
  def self.drop(config, database)
    connect(config.merge(database: 'postgres')) { |server| drop_database(server, database) }
  end

  # A connection outside of ActiveRecord's pools, for the time of the block
  #
  # @return [void]
  def self.connect(config)
    connection = ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.new(config)
    yield connection
  ensure
    connection&.disconnect!
  end

  class << self
    private

    # Under another name until it is complete
    def build(server, config, template, name)
      server.select_values("SELECT datname FROM pg_database WHERE datname ~ '^bss_template_#{name}_([0-9a-f]+|incomplete)$'")
            .each { |stale| drop_database(server, stale) }
      server.execute("CREATE DATABASE bss_template_#{name}_incomplete")
      yield config.merge(database: "bss_template_#{name}_incomplete")
      server.execute("ALTER DATABASE bss_template_#{name}_incomplete RENAME TO #{template}")
    end

    def exists?(server, database)
      server.select_value("SELECT 1 FROM pg_database WHERE datname = #{server.quote(database)}")
    end

    # FORCE: an interrupted run may have left a session behind
    def drop_database(server, database)
      server.execute("DROP DATABASE IF EXISTS #{server.quote_table_name(database)} WITH (FORCE)")
    end
  end
end
