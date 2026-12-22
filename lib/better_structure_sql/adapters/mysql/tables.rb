# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Tables, read with SHOW CREATE TABLE
      #
      # One statement per table, like mysqldump: information_schema answers for all tables at
      # once but leaves clauses out (see {TableDefinition}).
      module Tables
        # Default the server rejects under NO_ZERO_DATE or NO_ZERO_IN_DATE
        ZERO_DATE = /\A'\d{4}-(?:00|\d\d-00)/

        # Start of the first history partition of a system-versioned table
        HISTORY_START = /\APARTITION BY SYSTEM_TIME .* STARTS /

        # Engines of tables that live on another server
        REMOTE_ENGINES = %w[CONNECT FEDERATED SPHINX SPIDER].freeze

        # Fetch all tables from the current database, MariaDB's system-versioned ones included
        #
        # Tables of another server are left out: their options and comments can hold its password.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of table hashes with :name, :schema, :engine, :collation, :columns,
        #   :primary_key (column names) and :primary_key_definition, :constraints, :other_items (further
        #   entries of the CREATE TABLE list), :options and :partitioning (SQL fragments or nil), :settings
        #   (session variables the statement needs)
        def fetch_tables(connection)
          tables = table_definitions(connection)
          spatial_references = fetch_spatial_references(connection, tables)

          tables.map do |table|
            definition = table[:definition]

            {
              name: table[:name],
              schema: table[:schema],
              engine: table[:engine],
              collation: table[:collation],
              columns: definition.columns.map { |column| dump_column(connection, table, column, spatial_references[[table[:name], column[:name]]]) },
              primary_key: definition.primary_key,
              primary_key_definition: definition.primary_key_definition,
              constraints: definition.constraints.sort_by { |constraint| name_order(constraint[:name]) },
              other_items: definition.other_items + inline_keys(table).map { |key| key_item(key) },
              options: definition.options,
              partitioning: definition.partitioning,
              settings: { **time_zone_settings(definition), **table[:settings] }
            }
          end
        end

        private

        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<String>] Names of the tables a dump leaves out because they live on another server
        def remote_tables(connection)
          remote_table_engines(connection).map(&:first)
        end

        # @return [Array<Array(String, String)>] Name and engine of these tables
        def remote_table_engines(connection)
          connection.select_rows(<<~SQL.squish)
            SELECT TABLE_NAME, ENGINE
            FROM information_schema.TABLES
            WHERE TABLE_SCHEMA = DATABASE()
              AND ENGINE IN (#{quoted_list(connection, REMOTE_ENGINES)})
            ORDER BY TABLE_NAME, CAST(TABLE_NAME AS BINARY)
          SQL
        end

        # Tables with their parsed definition: read once per dump, for the tables, indexes and foreign keys
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Table hashes with :name, :schema, :engine, :collation, :versioned, :settings and :definition
        def table_definitions(connection)
          @table_definitions || with_dump_session(connection, nil) { @table_definitions }
        end

        def read_table_definitions(connection)
          rows = table_rows(connection)
          # In any character set, the server prints some 4-byte characters of an expression as "????"
          connection.execute('SET SESSION character_set_results = binary')
          tables = rows.map do |name, schema, engine, collation, type|
            definition = TableDefinition.new(show_create(connection, "SHOW CREATE TABLE #{quote_identifier(name)}", 1))
            { name:, schema:, engine:, collation:, versioned: type == 'SYSTEM VERSIONED', settings: table_settings(definition), definition: }
          end
          connection.execute('SET SESSION character_set_results = utf8mb4')
          tables
        end

        def table_rows(connection)
          rows = connection.select_rows(<<~SQL.squish)
            SELECT TABLE_NAME, TABLE_SCHEMA, ENGINE, TABLE_COLLATION, TABLE_TYPE
            FROM information_schema.TABLES
            WHERE TABLE_SCHEMA = DATABASE()
              AND TABLE_TYPE IN ('BASE TABLE', 'SYSTEM VERSIONED')
            ORDER BY TABLE_NAME, CAST(TABLE_NAME AS BINARY)
          SQL
          rows = rows.reject { |_name, _schema, engine, *| REMOTE_ENGINES.include?(engine) }
          # MySQL ignores case or not by lower_case_table_names, which depends on the operating system
          mariadb? ? rows : rows.sort_by(&:first)
        end

        # MySQL refuses zero dates by default, in CREATE TABLE and again whenever the table is altered
        #
        # @return [Hash<Symbol, String>] Session variables for statements on the table
        def table_settings(definition)
          return {} if mariadb?

          zero_dates = definition.columns.any? { |column| column[:type].match?(/\Adate|\Atimestamp/) && ZERO_DATE.match?(column[:default].to_s) }
          zero_dates ? { sql_mode: '' } : {}
        end

        # The definition was read in this time zone, see {Session::DUMP_TIME_ZONE}
        #
        # @return [Hash<Symbol, String>] Session variables for CREATE TABLE
        def time_zone_settings(definition)
          defaults = definition.columns.select { |column| column[:type].start_with?('timestamp') }.filter_map { |column| column[:default] }
          zoned = defaults.any? { |default| default.start_with?("'") && !ZERO_DATE.match?(default) }
          zoned || HISTORY_START.match?(definition.partitioning.to_s) ? { time_zone: Session::DUMP_TIME_ZONE } : {}
        end
      end
    end
  end
end
