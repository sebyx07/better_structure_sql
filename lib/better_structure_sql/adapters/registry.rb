# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    # Builds the adapter that reads the database behind a connection
    #
    # Every call builds a new one: adapters remember what they read (the server
    # version, ...), and one kept for the next dump would answer with stale facts
    # and keep a closed connection alive.
    class Registry
      class << self
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter]
        # @param adapter_override [Symbol] :postgresql, :mysql or :sqlite; :auto detects it from the connection
        # @return [BaseAdapter] New adapter instance
        # @raise [AdapterError] If the database is not supported or its driver gem is missing
        # @raise [ConfigurationError] If the override is not an adapter
        def adapter_for(connection, adapter_override: :auto)
          case adapter_override == :auto ? detect(connection) : adapter_override
          when :postgresql
            require_relative 'postgresql_adapter'
            require_driver!('pg', 'PostgreSQL')
            PostgresqlAdapter.new(connection)
          when :mysql
            require_relative 'mysql_adapter'
            require_driver!(mysql_driver_gem(connection), 'MySQL')
            MysqlAdapter.new(connection)
          when :sqlite
            require_relative 'sqlite_adapter'
            require_driver!('sqlite3', 'SQLite')
            SqliteAdapter.new(connection)
          else
            raise ConfigurationError, "Invalid adapter: #{adapter_override.inspect}. " \
                                      "Valid options: #{Configuration::ADAPTERS.map(&:inspect).join(', ')}"
          end
        end

        private

        # Detect adapter from ActiveRecord connection
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter]
        # @return [Symbol] Adapter name
        def detect(connection)
          case connection.adapter_name.downcase
          when 'postgresql', 'postgis'
            :postgresql
          when 'mysql2', 'mysql', 'trilogy'
            :mysql
          when 'sqlite3', 'sqlite'
            :sqlite
          else
            raise AdapterError, "Unsupported database adapter: #{connection.adapter_name}. " \
                                'Supported: postgresql, postgis, mysql2, trilogy, sqlite3'
          end
        end

        # Driver gem backing a MySQL connection: trilogy (the Rails 7.1+
        # default) or mysql2
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter]
        # @return [String] Gem name
        def mysql_driver_gem(connection)
          connection.adapter_name.casecmp?('trilogy') ? 'trilogy' : 'mysql2'
        end

        # Require a database driver gem, failing with installation instructions
        # @param gem_name [String] Driver gem (pg, mysql2, trilogy, sqlite3)
        # @param database [String] Human-readable database name
        # @raise [AdapterError] If the gem is not installed
        def require_driver!(gem_name, database)
          require gem_name
        rescue LoadError => e
          raise AdapterError, "#{database} support requires the #{gem_name} gem (#{e.message}). " \
                              "Add to your Gemfile: gem \"#{gem_name}\""
        end
      end
    end
  end
end
