# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Mysql
      # Views in dependency order
      module Views
        # A relation in a canonical (SHOW CREATE VIEW) view definition: the identifier
        # after FROM or [STRAIGHT_]JOIN, past any opening parentheses
        VIEW_RELATION_REFERENCE = /(?<![\w`])(?:from|(?:straight_)?join)\s*(?:\(\s*)*`((?:[^`]|``)+)`/i

        # Fetch all views from the current database, ordered so a view follows the views it reads
        #
        # The definition comes from SHOW CREATE VIEW, which (unlike
        # information_schema.VIEWS) does not qualify objects of the current
        # database with its name, so the dump loads into any database.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of view hashes with :schema, :name, :definition, :check_option, :updatable
        def fetch_views(connection)
          rows = connection.select_rows(<<~SQL.squish)
            SELECT TABLE_NAME, CHECK_OPTION, IS_UPDATABLE
            FROM information_schema.VIEWS
            WHERE TABLE_SCHEMA = DATABASE()
            ORDER BY TABLE_NAME
          SQL

          views = rows.map do |name, check_option, updatable|
            {
              schema: 'public', # MySQL doesn't use schemas like PostgreSQL
              name:,
              definition: view_select(connection, name),
              check_option:,
              updatable: updatable == 'YES'
            }
          end
          order_by_dependencies(views, view_dependencies(connection, views))
        end

        private

        # Extract the SELECT statement (plus any WITH CHECK OPTION) from SHOW CREATE VIEW
        #
        # @return [String] View query
        # @raise [Error] If the statement cannot be parsed
        def view_select(connection, name)
          create_statement = show_create(connection, "SHOW CREATE VIEW #{quote_identifier(name)}", 1)
          select = create_statement[/\sVIEW\s+`(?:[^`]|``)+`\s+AS\s+(.*)\z/m, 1]
          raise Error, "Unable to parse definition of view #{name}: #{create_statement}" unless select

          select
        end

        # Which views of the current database each view reads
        #
        # information_schema.VIEW_TABLE_USAGE exists on MySQL 8.0.13+ only. On
        # MariaDB and older MySQL the view's own definition is scanned instead:
        # SHOW CREATE VIEW backtick-quotes every identifier and writes every
        # relation right after FROM or JOIN (comma joins become JOIN), so only
        # those count. A column alias, table alias or qualifier named like
        # another view is not a reference: as an edge it could close a cycle
        # and put a view before the view it reads.
        #
        # @param views [Array<Hash>] Views with :name and :definition
        # @return [Hash<String, Array<String>>] View name => names of views it reads
        def view_dependencies(connection, views)
          return view_table_usage(connection) if !mariadb? && version_at_least?(database_version, '8.0.13')

          names = views.to_set { |view| view[:name] }
          views.to_h do |view|
            referenced = view[:definition].scan(VIEW_RELATION_REFERENCE).flatten.map { |name| name.gsub('``', '`') }
            [view[:name], referenced.select { |name| names.include?(name) }.uniq - [view[:name]]]
          end
        end

        # @return [Hash<String, Array<String>>] View name => names of the relations it reads
        def view_table_usage(connection)
          rows = connection.select_rows(<<~SQL.squish)
            SELECT VIEW_NAME, TABLE_NAME
            FROM information_schema.VIEW_TABLE_USAGE
            WHERE VIEW_SCHEMA = DATABASE() AND TABLE_SCHEMA = DATABASE()
            ORDER BY VIEW_NAME, TABLE_NAME
          SQL

          rows.group_by(&:first).transform_values { |pairs| pairs.map(&:last) }
        end
      end
    end
  end
end
