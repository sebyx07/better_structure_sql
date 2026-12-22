# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Text search dictionaries and configurations
      #
      # Parsers and templates are built on C functions, so only an extension can provide them.
      module TextSearch
        # Fetch text search dictionaries and configurations from the database
        #
        # Dictionaries come first: configurations map token types to them.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of hashes with :type ('dictionary' or 'configuration'), :schema, :name, :comment and
        #   :template, :options (dictionary) or :parser, :mappings (configuration); references are [schema, name] pairs
        def fetch_text_search_objects(connection)
          fetch_text_search_dictionaries(connection) + fetch_text_search_configurations(connection)
        end

        private

        # Fetch dictionaries by name, except that a thesaurus follows all others: it names
        # the dictionary it uses in its options, which pg_depend does not record
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Dictionaries; :options is SQL as PostgreSQL stores it, or nil
        def fetch_text_search_dictionaries(connection)
          query = <<~SQL.squish
            SELECT
              n.nspname AS schema,
              d.dictname AS name,
              tn.nspname AS template_schema,
              t.tmplname AS template_name,
              d.dictinitoption AS options,
              obj_description(d.oid, 'pg_ts_dict') AS comment
            FROM pg_ts_dict d
            JOIN pg_namespace n ON n.oid = d.dictnamespace
            JOIN pg_ts_template t ON t.oid = d.dicttemplate
            JOIN pg_namespace tn ON tn.oid = t.tmplnamespace
            WHERE n.nspname = '#{DUMPED_SCHEMA}'
              AND NOT EXISTS (
                SELECT 1 FROM pg_depend ext
                WHERE ext.classid = 'pg_ts_dict'::regclass AND ext.objid = d.oid AND ext.deptype = 'e'
              )
            ORDER BY t.tmplname = 'thesaurus', d.dictname
          SQL

          connection.select_all(query).map do |row|
            {
              type: 'dictionary',
              schema: row['schema'],
              name: row['name'],
              template: row.values_at('template_schema', 'template_name'),
              options: row['options'],
              comment: row['comment']
            }
          end
        end

        # Fetch configurations with their token type mappings
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Configurations by name
        def fetch_text_search_configurations(connection)
          connection.select_all(text_search_configurations_query).group_by { |row| row['name'] }.map do |name, rows|
            {
              type: 'configuration',
              schema: rows.first['schema'],
              name:,
              parser: rows.first.values_at('parser_schema', 'parser_name'),
              mappings: build_text_search_mappings(rows),
              comment: rows.first['comment']
            }
          end
        end

        # SQL query returning one row per configuration, token type and dictionary
        # (one row without token type for a configuration that maps none)
        #
        # @return [String] SQL query string
        def text_search_configurations_query
          <<~SQL.squish
            SELECT
              n.nspname AS schema,
              c.cfgname AS name,
              pn.nspname AS parser_schema,
              p.prsname AS parser_name,
              obj_description(c.oid, 'pg_ts_config') AS comment,
              token.alias AS token,
              dn.nspname AS dictionary_schema,
              d.dictname AS dictionary_name
            FROM pg_ts_config c
            JOIN pg_namespace n ON n.oid = c.cfgnamespace
            JOIN pg_ts_parser p ON p.oid = c.cfgparser
            JOIN pg_namespace pn ON pn.oid = p.prsnamespace
            LEFT JOIN pg_ts_config_map m ON m.mapcfg = c.oid
            LEFT JOIN LATERAL ts_token_type(c.cfgparser) token ON token.tokid = m.maptokentype
            LEFT JOIN pg_ts_dict d ON d.oid = m.mapdict
            LEFT JOIN pg_namespace dn ON dn.oid = d.dictnamespace
            WHERE n.nspname = '#{DUMPED_SCHEMA}'
              AND NOT EXISTS (
                SELECT 1 FROM pg_depend ext
                WHERE ext.classid = 'pg_ts_config'::regclass AND ext.objid = c.oid AND ext.deptype = 'e'
              )
            ORDER BY c.cfgname, m.maptokentype, m.mapseqno
          SQL
        end

        # Group the token types that share a dictionary list, in the parser's token order
        #
        # @param rows [Array<Hash>] Rows of one configuration
        # @return [Array<Hash>] Array of mapping hashes with :tokens, :dictionaries
        def build_text_search_mappings(rows)
          dictionaries = rows.select { |row| row['token'] }.group_by { |row| row['token'] }.transform_values do |mapped|
            mapped.map { |row| row.values_at('dictionary_schema', 'dictionary_name') }
          end
          dictionaries.keys.group_by { |token| dictionaries[token] }.map { |list, tokens| { tokens:, dictionaries: list } }
        end
      end
    end
  end
end
