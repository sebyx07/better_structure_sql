# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Views and what they need to exist
      module Views
        # A relation in the canonical definition of a view: the database and name after
        # FROM or [STRAIGHT_]JOIN, past any opening parentheses
        VIEW_RELATION_REFERENCE = /(?<![\w`])(?:from|(?:straight_)?join)\s*(?:\(\s*)*(#{Catalog::QUOTED_NAME})\.(#{Catalog::QUOTED_NAME})/i

        # A CREATE statement as SHOW CREATE VIEW writes it
        VIEW_STATEMENT = /
          \ACREATE\ (?:ALGORITHM=(?<algorithm>\w+)\ )?#{StoredCode::DEFINER_CLAUSE}?(?:SQL\ SECURITY\ (?<security>\w+)\ )?
          VIEW\ (?<name>#{Catalog::QUOTED_NAME})(?<columns>\ \(#{Catalog::QUOTED_NAME}(?:,#{Catalog::QUOTED_NAME})*\))?\ AS\ (?<select>.*)\z
        /mx

        # What tells where the query of a view names a database: a name of two parts at least (what stands
        # before it, its first two parts, what follows them), and what the meaning of a FROM depends on
        QUERY_TOKEN = /
          (?<place>(?<![\w`])(?:from|(?:straight_)?join|nextval|lastval|setval)\s*(?<opened>(?:\(\s*)*))?
          (?<database>#{TableDefinition::IDENTIFIER})\.(?<name>#{TableDefinition::IDENTIFIER})(?<more>[.(])? |
          #{TableDefinition::STRING} | #{TableDefinition::IDENTIFIER} | (?<![\w`])select(?!\w) | [()]
        /xi

        # Fetch all views from the current database in name order
        #
        # The statement comes from SHOW CREATE VIEW, one query per view: the VIEW_DEFINITION
        # of information_schema qualifies every table and column with the name of the current
        # database, so the dump would not load into another one.
        #
        # Views that no server could create again are left out, see {#unloadable_views}.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of view hashes with :schema, :name, :sql (complete statement without
        #   the last ";"), :definition (its query), :check_option, :updatable
        def fetch_views(connection)
          unloadable = unloadable_views(connection).pluck(:name)
          rows = connection.select_rows(<<~SQL.squish)
            SELECT TABLE_NAME, CHECK_OPTION, IS_UPDATABLE, COLLATION_CONNECTION, TABLE_SCHEMA
            FROM information_schema.VIEWS
            WHERE TABLE_SCHEMA = DATABASE()
            ORDER BY TABLE_NAME, CAST(TABLE_NAME AS BINARY)
          SQL

          in_name_order(rows, &:first).filter_map do |name, check_option, updatable, collation, database|
            next if unloadable.include?(name)

            statement = view_statement(connection, name)
            select = without_database(statement[:select], database)
            {
              schema: 'public', # MySQL doesn't use schemas like PostgreSQL
              name:,
              sql: view_sql(connection, statement, select, collation),
              definition: select,
              check_option:,
              updatable: updatable == 'YES'
            }
          end
        end

        # Which relations each view reads: all that the order of a dump depends on
        #
        # The server resolves the query of a view when it creates it, and the stored functions the
        # query calls. Those exist by then: routines come before tables, because the server does not
        # look into their bodies, so they need nothing themselves.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Hash<String, Array<String>>] CreationOrder key of a view => keys of the relations it reads
        def fetch_dependencies(connection)
          references = view_table_usage? ? view_table_usage(connection) : references_in_definitions(connection)

          references.group_by(&:first).to_h do |view, pairs|
            [CreationOrder.relation_key(view), pairs.map { |_, relation| CreationOrder.relation_key(relation) }.uniq]
          end
        end

        private

        # Views whose CREATE VIEW fails, so that one of them would stop the load of the whole dump
        #
        # @return [Array<Hash>] View hashes with :name, :reason and optionally :fix
        def unloadable_views(connection)
          remote = views_reading(connection, remote_tables(connection)).sort

          remote.map { |name| { name:, reason: 'reads a table that is not in the dump' } } +
            broken_views(connection, remote).map { |name| { name:, reason: 'reads a table, column or function that does not exist', fix: 'Repair or drop it' } }
        end

        # The server keeps a view when what it reads is dropped, and says so in its TABLE_COMMENT.
        # A DEFINER that is missing or lacks privileges does not count: the dump has none.
        #
        # @param except [Array<String>] Views not to look at
        # @return [Array<String>] View names
        def broken_views(connection, except)
          names = connection.select_values('SELECT TABLE_NAME FROM information_schema.VIEWS WHERE TABLE_SCHEMA = DATABASE() ORDER BY TABLE_NAME') - except
          return [] if names.empty?

          # MariaDB only finds out when it opens the view, which selecting CREATE_TIME makes it do.
          # It opens every table the names allow, and fails when one is on a server that is down.
          rows = connection.select_rows(<<~SQL.squish)
            SELECT TABLE_NAME, TABLE_COMMENT, CREATE_TIME
            FROM information_schema.TABLES
            WHERE TABLE_SCHEMA = DATABASE() AND TABLE_TYPE = 'VIEW' AND TABLE_NAME IN (#{quoted_list(connection, names)})
            ORDER BY TABLE_NAME, CAST(TABLE_NAME AS BINARY)
          SQL
          rows.filter_map { |name, comment, _| name unless comment == 'VIEW' }
        end

        # @return [Array<String>] Views that read any of the tables, directly or through other views
        def views_reading(connection, tables)
          return [] if tables.empty?

          dependencies = fetch_dependencies(connection)
          reading = tables.map { |table| CreationOrder.relation_key(table) }
          # Grows while it is iterated
          reading.each { |key| reading.concat(dependencies.filter_map { |view, relations| view if relations.include?(key) } - reading) }
          reading.drop(tables.size).map { |key| key.delete_prefix(CreationOrder::RELATION_PREFIX) }
        end

        # @return [MatchData] Parts of the view's CREATE statement
        # @raise [Error] If the statement cannot be parsed
        def view_statement(connection, name)
          create_statement = show_create(connection, "SHOW CREATE VIEW #{quote_identifier(name)}", 1)
          create_statement.match(VIEW_STATEMENT) || raise(Error, "Unable to parse definition of view #{name}: #{create_statement}")
        end

        # CREATE statement with the attributes that differ from what the server assumes
        #
        # The DEFINER is left out: the account may not exist where the dump is loaded.
        def view_sql(connection, statement, select, collation)
          algorithm = " ALGORITHM = #{statement[:algorithm]}" unless [nil, 'UNDEFINED'].include?(statement[:algorithm])
          security = ' SQL SECURITY INVOKER' if statement[:security] == 'INVOKER'
          sql = "CREATE OR REPLACE#{algorithm}#{security} VIEW #{statement[:name]}#{statement[:columns]} AS\n#{select}"
          in_session("#{sql};", stored_settings(connection, collation)).delete_suffix(';')
        end

        # A view that names the dumped database would go on reading that one, wherever the dump is loaded
        #
        # Both servers keep the database a statement names before a function. MariaDB writes it before
        # sequences, and before every table and column of a view that also reads JSON_TABLE or another
        # database. In any other place, `a`.`b` is a column b of a table or alias a, even one named like the database:
        # also after the FROM of EXTRACT(YEAR FROM ...) and TRIM(... FROM ...), whose parentheses hold no SELECT.
        def without_database(select, database)
          queries = [false] # for each open parenthesis: whether a SELECT stands in it
          select.gsub(QUERY_TOKEN) do |match|
            parts = Regexp.last_match
            relation = parts[:place] && (queries.last || !parts[:place].match?(/\Afrom/i))
            follow_parentheses(queries, parts)
            next match unless parts[:database] == quote_identifier(database) && (relation || parts[:more])

            "#{parts[:place]}#{parts[:name]}#{parts[:more]}"
          end
        end

        def follow_parentheses(queries, parts)
          case parts[0]
          when ')' then queries.pop
          when /\Aselect\z/i then queries[-1] = true
          when '(' then queries << false
          else "#{parts[:opened]}#{parts[:more]}".count('(').times { queries << false }
          end
        end

        # @return [Boolean] Whether information_schema.VIEW_TABLE_USAGE exists
        def view_table_usage?
          !mariadb? && version_at_least?(database_version, '8.0.13')
        end

        # @return [Array<Array(String, String)>] View and relation of the current database it reads
        def view_table_usage(connection)
          connection.select_rows(<<~SQL.squish)
            SELECT VIEW_NAME, TABLE_NAME
            FROM information_schema.VIEW_TABLE_USAGE
            WHERE VIEW_SCHEMA = DATABASE() AND TABLE_SCHEMA = DATABASE()
            ORDER BY VIEW_NAME, TABLE_NAME
          SQL
        end

        # Reads the relations out of the definitions, for servers that do not list them
        #
        # A definition backtick-quotes every identifier and writes every relation with
        # its database right after FROM or JOIN (comma joins become JOIN), so only those
        # count. A column alias, table alias or qualifier named like another view is not a
        # reference: as an edge it could close a cycle and put a view before the view it reads.
        #
        # @return [Array<Array(String, String)>] View and relation of the current database it reads
        def references_in_definitions(connection)
          rows = connection.select_rows(<<~SQL.squish)
            SELECT TABLE_NAME, TABLE_SCHEMA, VIEW_DEFINITION
            FROM information_schema.VIEWS
            WHERE TABLE_SCHEMA = DATABASE()
            ORDER BY TABLE_NAME, CAST(TABLE_NAME AS BINARY)
          SQL

          rows.flat_map do |view, database, definition|
            relations = definition.scan(VIEW_RELATION_REFERENCE).select { |schema, _| schema == quote_identifier(database) }
            relations.map { |_, relation| [view, relation[1..-2].gsub('``', '`')] }
          end
        end
      end
    end
  end
end
