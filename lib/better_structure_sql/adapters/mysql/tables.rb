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

        # MariaDB 11.8: a constant that an expression compares a TIMESTAMP with
        LOCAL_TIME = %r{TIMESTAMP/\*WITH LOCAL TIME ZONE\*/'[^']*'}

        # Collations without the rules of a language: only case makes two strings of printable ASCII characters equal
        CASE_ONLY = /\A(?:utf8(?:mb[34])?_(?:general|unicode|unicode_520|0900_ai|uca1400_ai)|latin1_swedish)_ci\z/

        # A string of printable ASCII characters. The servers write the others with a backslash, or as they are
        PLAIN = /\A[ -~&&[^\\]]*\z/
        private_constant :CASE_ONLY, :PLAIN

        # Engines of tables that live on another server
        REMOTE_ENGINES = %w[CONNECT FEDERATED SPHINX SPIDER].freeze

        # Fetch all tables from the current database, MariaDB's system-versioned ones included
        #
        # Tables of another server are left out: their options and comments can hold its password.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of table hashes with :name, :schema, :engine, :collation, :columns,
        #   :primary_key (column names) and :primary_key_definition, :constraints, :other_items (further
        #   entries of the CREATE TABLE list: keys and foreign keys too), :options and :partitioning (SQL fragments or nil), :settings
        #   (session variables the statement needs)
        def fetch_tables(connection)
          tables = table_definitions(connection)
          spatial_references = fetch_spatial_references(connection, tables)
          foreign_keys = foreign_keys_of(tables).group_by { |foreign_key| foreign_key[:table] }
          nullable = tables.to_h { |table| [table[:name], table[:definition].columns.to_h { |column| column.values_at(:name, :nullable) }] }

          tables.map do |table|
            definition = table[:definition]
            table_foreign_keys = foreign_keys.fetch(table[:name], [])
            lenient = refused_column?(table) || table_foreign_keys.any? { |foreign_key| refused_foreign_key?(foreign_key, nullable) }

            {
              name: table[:name],
              schema: table[:schema],
              engine: table[:engine],
              collation: table[:collation],
              columns: definition.columns.map { |column| dump_column(connection, table, column, spatial_references[[table[:name], column[:name]]]) },
              primary_key: definition.primary_key,
              primary_key_definition: definition.primary_key_definition,
              constraints: definition.constraints.sort_by { |constraint| constraint[:name] },
              other_items: definition.other_items + sorted_keys(definition).map { |key| key_item(key) } +
                table_foreign_keys.map { |foreign_key| foreign_key_item(foreign_key) },
              options: definition.options,
              partitioning: definition.partitioning,
              settings: { **time_zone_settings(definition), **(lenient ? { sql_mode: '' } : {}) }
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
          connection.select_rows(<<~SQL.squish).sort
            SELECT TABLE_NAME, ENGINE
            FROM information_schema.TABLES
            WHERE TABLE_SCHEMA = DATABASE()
              AND ENGINE IN (#{quoted_list(connection, REMOTE_ENGINES)})
          SQL
        end

        # Tables with their parsed definition: read once per dump, for the tables, indexes and foreign keys
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Table hashes with :name, :schema, :engine, :collation, :definition and :repeated_values
        def table_definitions(connection)
          @table_definitions || with_dump_session(connection, nil) { @table_definitions }
        end

        def read_table_definitions(connection)
          rows = table_rows(connection)
          # In any character set, the server prints some 4-byte characters of an expression as "????"
          connection.execute('SET SESSION character_set_results = binary')
          tables = rows.map do |name, schema, engine, collation|
            { name:, schema:, engine:, collation:, definition: read_definition(connection, "SHOW CREATE TABLE #{quote_identifier(name)}") }
          end
          connection.execute('SET SESSION character_set_results = utf8mb4')
          repeating = tables_with_repeated_values(connection, tables)
          tables.map { |table| table.merge(repeated_values: repeating.include?(table[:name])) }
        end

        # Tables with an ENUM or SET that lists a value twice. The collation tells what is the same value: upper and lower
        # case, but also 'resume' and 'résumé', or 'c' and 'ch' in Lithuanian. The server is asked about the few lists that
        # can have such values, once for all of them.
        #
        # @return [Array<String>] Their names
        def tables_with_repeated_values(connection, tables)
          repeated, others = value_lists(connection, tables).partition { |list| list[:values].uniq.size < list[:values].size }
          unclear = others.reject { |list| list[:collation].match?(/bin(?:ary)?\z/) || clearly_different?(list) }
          return repeated.pluck(:table) if unclear.empty?

          queries = unclear.map.with_index do |list, index|
            first, *rest = list[:values]
            "SELECT #{index} FROM (SELECT #{first} AS value#{rest.map { |value| " UNION ALL SELECT #{value}" }.join}) list " \
              "HAVING COUNT(*) > COUNT(DISTINCT CONVERT(value USING #{list[:collation][/\A[^_]+/]}) COLLATE #{list[:collation]})"
          end
          repeated.pluck(:table) | unclear.values_at(*connection.select_values(driver_text(queries.join(' UNION ALL ')))).pluck(:table)
        end

        def clearly_different?(list)
          values = list[:values]
          list[:collation].match?(CASE_ONLY) && values.all?(PLAIN) && values.uniq(&:downcase).size == values.size
        end

        # @return [Array<Hash>] :table, :values (as SQL) and :collation of each ENUM and SET column
        def value_lists(connection, tables)
          tables.flat_map do |table|
            table[:definition].columns.select { |column| column[:type].match?(/\A(?:enum|set)\(/) }.map do |column|
              collation = column[:collation] || default_collation(connection, column[:charset]) || table[:collation]
              { table: table[:name], values: column[:type].scan(TableDefinition::STRING), collation: }
            end
          end
        end

        # The servers convert times to the time zone of the session. MySQL's is the one of the dump throughout.
        #
        # MariaDB keeps a {LOCAL_TIME} as it was written, and takes it for a time in the zone of whoever opened the
        # table first. That is the zone the application has, and most likely this session.
        def read_definition(connection, show)
          sql = show_create(connection, show, 1)
          definition = TableDefinition.new(sql)
          return definition unless mariadb? && time_zone_settings(definition).any?

          local_times = sql.scan(LOCAL_TIME)
          connection.execute("SET @dump_time_zone = @@SESSION.time_zone, SESSION time_zone = '#{Session::DUMP_TIME_ZONE}'")
          begin
            TableDefinition.new(show_create(connection, show, 1).gsub(LOCAL_TIME) { local_times.shift })
          ensure
            connection.execute('SET SESSION time_zone = @dump_time_zone')
          end
        end

        def table_rows(connection)
          rows = connection.select_rows(<<~SQL.squish)
            SELECT TABLE_NAME, TABLE_SCHEMA, ENGINE, TABLE_COLLATION
            FROM information_schema.TABLES
            WHERE TABLE_SCHEMA = DATABASE()
              AND TABLE_TYPE IN ('BASE TABLE', 'SYSTEM VERSIONED')
          SQL
          rows.reject { |_name, _schema, engine, _collation| REMOTE_ENGINES.include?(engine) }.sort_by(&:first)
        end

        # Whether the server refuses a column in its strict default mode: a zero date (MySQL), an ENUM or SET that lists a
        # value twice
        def refused_column?(table)
          table[:repeated_values] || table[:definition].columns.any? { |column| zero_date?(column) }
        end

        # The same for a foreign key. Recent releases of MariaDB refuse one that would cascade a NULL to a NOT NULL column,
        # where older ones have created it
        #
        # @param nullable [Hash<String, Hash<String, Boolean>>] Table => column => whether it allows NULL
        def refused_foreign_key?(foreign_key, nullable)
          return false unless mariadb? && foreign_key[:foreign_schema].nil? && foreign_key[:on_update] == 'CASCADE'

          columns = nullable.fetch(foreign_key[:table])
          foreign_columns = nullable.fetch(foreign_key[:foreign_table], {})
          foreign_key[:columns].zip(foreign_key[:foreign_columns]).any? { |column, foreign_column| !columns[column] && foreign_columns[foreign_column] }
        end

        def zero_date?(column)
          !mariadb? && column[:type].match?(/\Adate|\Atimestamp/) && ZERO_DATE.match?(column[:default].to_s)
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
