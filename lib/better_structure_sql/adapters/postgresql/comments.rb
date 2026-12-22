# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Postgresql
      # Comments on database objects
      module Comments
        # Fetch comments on database objects
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Hash] Hash with object types as keys (:tables, :columns, :indexes, :views, :functions, :procedures);
        #   :columns is keyed by [table_name, column_name]
        def fetch_comments(connection)
          {
            tables: fetch_relation_comments(connection, %w[r p]),
            columns: fetch_column_comments(connection),
            indexes: fetch_relation_comments(connection, %w[i I]),
            views: fetch_relation_comments(connection, %w[v]),
            functions: fetch_routine_comments(connection, %w[f w]),
            procedures: fetch_routine_comments(connection, %w[p])
          }
        end

        private

        # Fetch comments on relations of the given kinds
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param relkinds [Array<String>] pg_class relkind codes
        # @return [Hash<String, String>] Hash of relation name => comment
        def fetch_relation_comments(connection, relkinds)
          query = <<~SQL.squish
            SELECT c.relname AS name, d.description AS comment
            FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            JOIN pg_description d ON d.objoid = c.oid AND d.classoid = 'pg_class'::regclass AND d.objsubid = 0
            WHERE c.relkind IN (#{relkinds.map { |kind| "'#{kind}'" }.join(', ')})
              AND n.nspname = '#{DUMPED_SCHEMA}'
              AND #{not_extension_member('c.oid')}
            ORDER BY c.relname
          SQL

          connection.select_all(query).to_h { |row| [row['name'], row['comment']] }
        end

        # Fetch comments on table and view columns
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Hash<Array(String, String), String>] Hash of [table_name, column_name] => comment
        def fetch_column_comments(connection)
          query = <<~SQL.squish
            SELECT
              c.relname as table_name,
              a.attname as column_name,
              d.description as comment
            FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            JOIN pg_attribute a ON a.attrelid = c.oid
            JOIN pg_description d ON d.objoid = c.oid AND d.classoid = 'pg_class'::regclass AND d.objsubid = a.attnum
            WHERE c.relkind IN ('r', 'p', 'v', 'm')
              AND n.nspname = '#{DUMPED_SCHEMA}'
              AND a.attnum > 0
              AND NOT a.attisdropped
              AND #{not_extension_member('c.oid')}
            ORDER BY c.relname, a.attnum
          SQL

          connection.select_all(query).to_h do |row|
            [[row['table_name'], row['column_name']], row['comment']]
          end
        end

        # Fetch comments on functions or procedures
        #
        # Keys are full signatures (e.g. "add(integer, integer)") so overloads keep
        # their own comment and the COMMENT ON statement is unambiguous.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @param prokinds [Array<String>] pg_proc prokind codes ('f' function, 'w' window, 'p' procedure)
        # @return [Hash<String, String>] Hash of routine signature => comment
        def fetch_routine_comments(connection, prokinds)
          query = <<~SQL.squish
            SELECT
              format('%I(%s)', p.proname, pg_get_function_identity_arguments(p.oid)) AS signature,
              d.description AS comment
            FROM pg_proc p
            JOIN pg_namespace n ON n.oid = p.pronamespace
            JOIN pg_description d ON d.objoid = p.oid AND d.classoid = 'pg_proc'::regclass
            WHERE n.nspname = '#{DUMPED_SCHEMA}'
              AND p.prokind IN (#{prokinds.map { |kind| connection.quote(kind) }.join(', ')})
              AND NOT EXISTS (
                SELECT 1 FROM pg_depend dep
                WHERE dep.classid = 'pg_proc'::regclass AND dep.objid = p.oid AND dep.deptype = 'e'
              )
            ORDER BY 1
          SQL

          connection.select_all(query).to_h { |row| [row['signature'], row['comment']] }
        end
      end
    end
  end
end
