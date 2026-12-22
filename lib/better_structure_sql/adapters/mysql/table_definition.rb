# frozen_string_literal: true

require 'strscan'

module BetterStructureSql
  module Adapters
    module Mysql
      # Takes the output of SHOW CREATE TABLE apart
      #
      # That statement is the only complete description of a table: information_schema has no FULLTEXT
      # parser, KEY_BLOCK_SIZE of an index or ALGORITHM of a partitioning, and cuts a binary default
      # at its first zero byte. Only what the dump writes in another way than the server is
      # recognized; every other clause is kept as text, so an unknown one still reaches the dump.
      class TableDefinition
        STRING = /'(?:[^'\\]++|\\.|'')*+'/m
        IDENTIFIER = /`(?:[^`]++|``)*+`/
        GROUP = /(?<group>\((?:[^()'`]++|#{STRING}|#{IDENTIFIER}|\g<group>)*+\))/

        # Text up to the next space or comma outside of strings, identifiers and parentheses
        WORD = /(?:[^\s,()'`]++|#{STRING}|#{IDENTIFIER}|#{GROUP})++/

        # One entry of a comma-separated list
        LIST_ITEM = /(?:[^,()'`]++|#{STRING}|#{IDENTIFIER}|#{GROUP})++/

        # MariaDB counts this one to the column type
        COMPRESSED = %r{/\*M?!\d+ COMPRESSED\*/}

        # MySQL wraps clauses older servers do not know in /*!80023 ... */, which is only the wrapping to remove.
        # MariaDB writes what has no effect in plain comments: options of another engine, /* mariadb-5.3 */ after a type.
        SERVER_COMMENT = %r{
          (?<kept>#{STRING}|#{IDENTIFIER}|#{COMPRESSED}) |
          [ ]?/\*(?!M?!)(?>#{STRING}|#{IDENTIFIER}|(?!\*/).)*\*/ | /\*M?!\d+[ ]? | [ ]?\*/
        }mx

        # A COMMENT clause, or a string or identifier that may hold text looking like one
        COMMENT = /(?<kept>#{STRING}|#{IDENTIFIER})| COMMENT(?: = |=| )#{STRING}/

        COLUMN_TYPE = /\w+#{GROUP}?(?: (?:unsigned|zerofill|#{COMPRESSED}))*/

        COLUMN_CLAUSES = {
          charset: /CHARACTER SET (?<value>\w+)/,
          collation: /COLLATE (?<value>\w+)/,
          expression: /GENERATED ALWAYS AS (?<value>#{GROUP})/,
          storage: /(?<value>VIRTUAL|STORED|PERSISTENT)\b/,
          not_null: /(?<value>NOT NULL)\b/,
          default: /DEFAULT (?<value>#{WORD})/,
          auto_increment: /(?<value>AUTO_INCREMENT)\b/,
          on_update: /ON UPDATE (?<value>#{WORD})/
        }.freeze

        # Types whose default the dump writes without the quotes MySQL prints
        NUMERIC_TYPE = /\A(?:tinyint|smallint|mediumint|int|bigint|decimal|float|double|year)\b/

        PRIMARY_KEY = /\APRIMARY KEY (?<key_parts>#{GROUP})(?<options>.*)\z/m
        KEY = /\A(?:(?<kind>\w+) )?KEY (?<name>#{IDENTIFIER}) (?<key_parts>#{GROUP})(?<options>.*)\z/m
        CHECK = /\ACONSTRAINT (?<name>#{IDENTIFIER}) (?<definition>CHECK .*)\z/m
        COLUMN_LIST = /\((?:[^`)]|#{IDENTIFIER})*+\)/
        FOREIGN_KEY = /
          \ACONSTRAINT\ (?<name>#{IDENTIFIER})\ FOREIGN\ KEY\ (?<columns>#{COLUMN_LIST})
          \ REFERENCES\ (?:(?<foreign_schema>#{IDENTIFIER})\.)?(?<foreign_table>#{IDENTIFIER})\ (?<foreign_columns>#{COLUMN_LIST})
          (?:\ ON\ DELETE\ (?<on_delete>[A-Z ]+?))?(?:\ ON\ UPDATE\ (?<on_update>[A-Z ]+))?\z
        /x

        CREATE_TABLE = /CREATE TABLE #{IDENTIFIER} /

        # Written from information_schema.TABLES, a value that changes with the data, or one that can hold a password:
        # a table keeps the CONNECTION of its former engine
        OMITTED_OPTION = /\A(?:DEFAULT\z|(?:ENGINE|CHARSET|COLLATE|AUTO_INCREMENT|CONNECTION)=)/

        QUOTED = /#{STRING}|#{IDENTIFIER}/
        ESCAPE = /''|\\[0nr\\]/n
        ESCAPED = { "''" => "'", '\\0' => "\0", '\\n' => "\n", '\\r' => "\r", '\\\\' => '\\' }.freeze

        # @return [Array<Hash>] Columns in table order
        attr_reader :columns

        # @return [Array<String>] Columns of the primary key, in key order
        attr_reader :primary_key

        # @return [String, nil] The PRIMARY KEY clause with prefix lengths, directions and options
        attr_reader :primary_key_definition

        # @return [Array<Hash>] CHECK constraints of the table with :name, :definition and :type
        attr_reader :constraints

        # @return [Array<Hash>] Secondary keys with :name, :kind (e.g. "UNIQUE"), :parts, :columns (one for each
        #   part, nil for an expression) and :options
        attr_reader :keys

        # @return [Array<Hash>] Foreign keys with :name, :columns, :foreign_schema (nil for the current database),
        #   :foreign_table, :foreign_columns, :on_delete and :on_update (nil when the server prints none)
        attr_reader :foreign_keys

        # @return [Array<String>] Everything else between the parentheses, e.g. "PERIOD FOR ..."
        attr_reader :other_items

        # @return [String, nil] Table options besides engine, charset and collation
        attr_reader :options

        # @return [String, nil] PARTITION BY clause
        attr_reader :partitioning

        # @param sql [String] Statement printed by SHOW CREATE TABLE
        # @raise [IntrospectionError] If the text is not such a statement
        def initialize(sql)
          text = printable(sql)
          text = text.gsub(SERVER_COMMENT, '\k<kept>') if text.include?('/*')
          scanner = StringScanner.new(text)
          scanner.skip(CREATE_TABLE)
          body = scanner.scan(GROUP)
          raise IntrospectionError, "Unable to parse table definition: #{sql}" unless body

          @columns = []
          @primary_key = []
          @constraints = []
          @keys = []
          @foreign_keys = []
          @other_items = []
          list(body).each { |item| read_item(item) }
          read_options(scanner)
        end

        private

        # MariaDB before 11 prints a binary default as raw bytes: those that are not text become x'...', as later versions write them
        def printable(sql)
          return sql if sql.valid_encoding?

          sql.b.gsub(QUOTED) do |token|
            next token if token.force_encoding(sql.encoding).valid_encoding?

            "x'#{token.b[1..-2].gsub(ESCAPE, ESCAPED).unpack1('H*')}'"
          end.force_encoding(sql.encoding)
        end

        def read_item(item)
          case item
          when /\A`/ then @columns << column(item)
          when PRIMARY_KEY
            parts, options = key_details(Regexp.last_match)
            @primary_key = key_columns(parts)
            @primary_key_definition = "PRIMARY KEY (#{parts.join(', ')})#{options}"
          when KEY then @keys << key(Regexp.last_match)
          when CHECK
            match = Regexp.last_match
            @constraints << { name: unquote(match[:name]), definition: match[:definition], type: :check }
          when FOREIGN_KEY then @foreign_keys << foreign_key(Regexp.last_match)
          else @other_items << item
          end
        end

        def read_options(scanner)
          words = []
          words << scanner.scan(WORD) while scanner.skip(/\s+/) && !scanner.match?(/PARTITION BY |\z/)

          @options = words.grep_v(OMITTED_OPTION).join(' ').presence
          @partitioning = scanner.rest.strip.presence
        end

        # @return [Hash] Column with :name, :type, :nullable, :default (a SQL fragment), :auto_increment,
        #   :on_update, :generated, :charset, :collation and :attributes (the remaining clauses as text)
        def column(item)
          scanner = StringScanner.new(item)
          name = unquote(scanner.scan(IDENTIFIER))
          scanner.skip(/ /)
          type = scanner.scan(COLUMN_TYPE)
          clauses, attributes = column_clauses(scanner)

          {
            name:,
            type:,
            nullable: !clauses.key?(:not_null),
            default: column_default(type, clauses[:default]),
            auto_increment: clauses.key?(:auto_increment),
            on_update: clauses[:on_update],
            generated: clauses[:expression] && generated(clauses),
            charset: clauses[:charset],
            collation: clauses[:collation],
            attributes: attributes.join(' ').presence
          }
        end

        def column_clauses(scanner)
          clauses = {}
          attributes = []
          while scanner.skip(/\s+/)
            clause, = COLUMN_CLAUSES.find { |_name, pattern| scanner.skip(pattern) }
            clause ? clauses[clause] = scanner[:value] : attributes << scanner.scan(WORD)
          end
          raise IntrospectionError, "Unable to parse column definition: #{scanner.string}" unless scanner.eos?

          [clauses, attributes]
        end

        def column_default(type, default)
          return if default == 'NULL'

          (NUMERIC_TYPE.match?(type) && default&.slice(/\A'([^']*)'\z/, 1)) || default
        end

        # PERSISTENT is MariaDB's alias for STORED
        def generated(clauses)
          { expression: clauses[:expression][1..-2], kind: clauses[:storage] == 'VIRTUAL' ? 'VIRTUAL' : 'STORED' }
        end

        def key(match)
          parts, options = key_details(match)
          { name: unquote(match[:name]), kind: match[:kind], columns: key_columns(parts), parts:, options: }
        end

        def foreign_key(match)
          {
            name: unquote(match[:name]),
            columns: list(match[:columns]).map { |name| unquote(name) },
            foreign_schema: match[:foreign_schema] && unquote(match[:foreign_schema]),
            foreign_table: unquote(match[:foreign_table]),
            foreign_columns: list(match[:foreign_columns]).map { |name| unquote(name) },
            on_delete: match[:on_delete],
            on_update: match[:on_update]
          }
        end

        def key_details(match)
          [list(match[:key_parts]), match[:options].rstrip]
        end

        # @return [Array<String, nil>] The column of each part, nil for an expression
        def key_columns(parts)
          parts.map { |part| part.match(/\A#{IDENTIFIER}/o) { |name| unquote(name[0]) } }
        end

        # @param group [String] Comma-separated list in parentheses
        # @return [Array<String>] Its entries
        def list(group)
          scanner = StringScanner.new(group[1..-2])
          items = []
          items << scanner.scan(LIST_ITEM).strip while scanner.skip(/,?/) && !scanner.eos?
          items
        end

        def unquote(identifier)
          identifier[1..-2].gsub('``', '`')
        end
      end
    end
  end
end
