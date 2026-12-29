# frozen_string_literal: true

module BetterStructureSql
  module Adapters
    module Sqlite
      # Ordinary and virtual tables, replayed verbatim from sqlite_master
      module Tables
        # PRAGMA table_xinfo "hidden" values marking generated columns
        GENERATED_COLUMN_KINDS = { 2 => 'VIRTUAL', 3 => 'STORED' }.freeze

        # First version whose PRAGMA table_list tells shadow tables from ordinary ones
        SHADOW_TABLES_VERSION = '3.37.0'

        # Without SQLite's own tables (sqlite_sequence, sqlite_stat1, ...)
        #
        # schema_migrations and ar_internal_metadata are dumped like on the other
        # adapters: a loaded dump needs schema_migrations for its INSERT, or every
        # migration is pending.
        TABLES_SQL = <<~'SQL'
          SELECT name, sql
          FROM sqlite_master
          WHERE type = 'table' AND name NOT LIKE 'sqlite\_%' ESCAPE '\'
          ORDER BY name
        SQL

        # Columns of every table; hidden = 1 marks a virtual table's internal columns
        COLUMNS_SQL = <<~SQL
          SELECT m.name, c.name, c.type, c."notnull", c.dflt_value, c.pk, c.hidden
          FROM sqlite_master m, pragma_table_xinfo(m.name, 'main') c
          WHERE m.type = 'table' AND c.hidden <> 1
          ORDER BY m.name, c.cid
        SQL

        SHADOW_TABLES_SQL = <<~SQL
          SELECT name
          FROM pragma_table_list
          WHERE schema = 'main' AND type = 'shadow'
          ORDER BY name
        SQL

        # content='articles' in the arguments of a full text index
        CONTENT_OPTION = /\bcontent\s*=\s*(?:(?<quote>["'`])(?<quoted>[^"'`]+)\k<quote>|(?<plain>[^"'`,)\s]+))/i
        private_constant :TABLES_SQL, :COLUMNS_SQL, :SHADOW_TABLES_SQL, :CONTENT_OPTION

        # Fetch all tables from the database
        #
        # :sql holds the original CREATE TABLE statement from sqlite_master (without query log tags), the
        # only lossless source for AUTOINCREMENT, WITHOUT ROWID, STRICT, generated
        # column expressions, collations and constraint names.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<Hash>] Array of table hashes with :name, :schema, :sql, :columns, :primary_key, :constraints
        def fetch_tables(connection)
          statements = connection.select_rows(TABLES_SQL).to_h.except(*shadow_table_names(connection))
          columns = connection.select_rows(COLUMNS_SQL).group_by(&:first)

          statements.map do |name, stored|
            sql = untagged_table(stored)
            table_columns = columns.fetch(name, [])
            {
              name:,
              schema: 'main',
              sql: terminable(sql),
              columns: table_columns.map { |row| build_column(sql, row) },
              primary_key: primary_key_columns(table_columns),
              constraints: extract_check_constraints(sql)
            }
          end
        end

        private

        # The statement without the comments of query log tags. They stand at its end, after STRICT or WITHOUT ROWID,
        # and after each column that was added later: ALTER TABLE copies the rest of its own text into the table's.
        #
        # @param sql [String] CREATE TABLE statement from sqlite_master
        # @return [String]
        def untagged_table(sql)
          sql = QueryLogTags.strip(sql, dialect: :sqlite)
          return sql unless sql.include?('/*')

          tokens = sql_tokens(sql)
          depth = 0
          tags = tokens.each_index.select do |position|
            depth += SqlScanner::NESTING.fetch(tokens[position], 0)
            depth == 1 && tokens[position + 1]&.match?(/\A[,)]/) && tokens[position - 1].end_with?(' ') && QueryLogTags.tags?(tokens[position])
          end
          # With the whitespace before it, which SQLite removes when nothing follows
          tags.reverse_each { |position| tokens.slice!(position - 1, 2) }
          tokens.join
        end

        # Tables that store the content of virtual tables (FTS5's "<name>_data", "<name>_idx", ...)
        #
        # CREATE VIRTUAL TABLE creates them together with their indexes, so a dump that
        # contains them does not load.
        #
        # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
        # @return [Array<String>] Table names
        # @raise [IntrospectionError] If the database has virtual tables and SQLite cannot tell which tables are theirs
        def shadow_table_names(connection)
          virtual_tables = connection.select_rows("SELECT name, sql FROM sqlite_master WHERE type = 'table' AND rootpage = 0 ORDER BY name")
          return [] if virtual_tables.empty?

          unless version_at_least?(database_version, SHADOW_TABLES_VERSION)
            raise IntrospectionError,
                  "Dumping the virtual table #{virtual_tables.first.first} needs SQLite #{SHADOW_TABLES_VERSION} or newer, " \
                  "this is #{database_version}. Upgrade the sqlite3 gem or the SQLite library it uses."
          end

          content_tables = content_tables(virtual_tables.map(&:last))
          connection.select_values(SHADOW_TABLES_SQL).reject { |name| content_tables.include?(name.downcase(:ascii)) }
        end

        # The tables full text search indexes from outside: fts5(title, content='docs_content'). SQLite tells shadow
        # tables by their names only, and takes this one for a part of a virtual table "docs".
        #
        # @param statements [Array<String>] CREATE VIRTUAL TABLE statements
        # @return [Set<String>] Table names in lower case, as SQLite compares them
        def content_tables(statements)
          statements.filter_map { |sql| sql.match(CONTENT_OPTION) { |option| (option[:quoted] || option[:plain]).downcase(:ascii) } }.to_set
        end

        # Build a column hash from a COLUMNS_SQL row
        #
        # The declared type is kept verbatim (e.g. "varchar(255)") because Rails
        # derives column limits from it.
        #
        # @param sql [String] CREATE TABLE statement (source of generation expressions)
        # @param row [Array] Row of COLUMNS_SQL
        # @return [Hash] Column hash
        def build_column(sql, row)
          _table, name, type, not_null, default, key_position, hidden = row
          {
            name:,
            type:,
            nullable: not_null.zero?,
            default:,
            primary_key: key_position.positive?,
            generated: generated_column(sql, name, GENERATED_COLUMN_KINDS[hidden])
          }
        end

        # Generation expression of a generated column, parsed from CREATE TABLE
        #
        # @param sql [String] CREATE TABLE statement
        # @param name [String] Column name
        # @param kind [String, nil] "VIRTUAL", "STORED" or nil for ordinary columns
        # @return [Hash, nil] { expression:, kind: } for generated columns
        def generated_column(sql, name, kind)
          return nil unless kind

          definition = table_elements(sql).find { |element| identifier_name(element.first) == name }
          _, open = code_positions(definition).each_cons(2).find do |keyword, following|
            definition[keyword].casecmp?('AS') && definition[following] == '('
          end
          raise IntrospectionError, "Unable to find expression of generated column #{name} in: #{sql}" unless open

          { expression: parenthesized(definition, open)[1...-1].join.strip, kind: }
        end

        # @param columns [Array<Array>] COLUMNS_SQL rows of one table
        # @return [Array<String>] Primary key column names in key order (pk is the 1-based position)
        def primary_key_columns(columns)
          columns.select { |row| row[5].positive? }.sort_by { |row| row[5] }.map(&:second)
        end

        # Extract named CHECK constraints from a CREATE TABLE statement
        #
        # @param sql [String] CREATE TABLE statement
        # @return [Array<Hash>] Constraint hashes whose :definition is "CHECK (...)"
        def extract_check_constraints(sql)
          return [] unless sql.match?(/\bCHECK\b/i)

          tokens = sql_tokens(sql)
          tokens.each_index.filter_map do |position|
            # casecmp? would allocate for every token
            next unless tokens[position].casecmp('CONSTRAINT').zero?

            following = tokens.drop(position + 1)
            name, check, open = code_positions(following)
            next unless open && following[check].casecmp?('CHECK') && following[open] == '('

            { name: identifier_name(following[name]), definition: "CHECK #{parenthesized(following, open).join}", type: :check }
          end
        end
      end
    end
  end
end
