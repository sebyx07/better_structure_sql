# frozen_string_literal: true

module BetterStructureSql
  # A compact map of a database: one line per table with its columns, keys and
  # relations, and a Mermaid diagram of how the tables connect
  #
  # A schema dump says everything and is too long to read, for a person new to the
  # project as much as for a coding agent. The map says what is needed to write a
  # query, in a fraction of the text.
  class SchemaMap
    # Diagrams with more relations than this are unreadable: draw a part of the schema instead
    MAX_DIAGRAM_RELATIONS = 60

    # Tables every Rails app has, about which there is nothing to know
    INTERNAL_TABLES = %w[ar_internal_metadata schema_migrations better_structure_sql_schema_versions].freeze
    TIMESTAMPS = %w[created_at updated_at].freeze

    LEGEND = '`*` primary key, `!` not null, `=` unique, `->` foreign key, `~>` named like a foreign key but not one'

    IDENTIFIER = SchemaDiff::ObjectKey::IDENTIFIER
    # A column in an index, however it is sorted; an expression is something else
    INDEX_COLUMN = /(?<name>#{IDENTIFIER})(?:\s+COLLATE\s+#{SchemaDiff::ObjectKey::NAME})?(?:\s+[\w.]+_ops)?(?:\s+(?:ASC|DESC))?(?:\s+NULLS\s+(?:FIRST|LAST))?/i
    # The columns of a unique index. A partial one makes nothing unique
    UNIQUE_INDEX = /\ACREATE\s+UNIQUE\s+INDEX\s(?:#{SchemaDiff::ObjectKey::QUOTED_IDENTIFIER}|[^("`])+\((?<columns>#{INDEX_COLUMN}(?:,\s*#{INDEX_COLUMN})*)\)(?!(?:#{SchemaDiff::ObjectKey::QUOTED_IDENTIFIER}|[^"`])*\bWHERE\b)/im
    # PostgreSQL reports a foreign key as text: FOREIGN KEY (a, b) REFERENCES t(c, d) ...
    KEY_COLUMN = /(?:PERIOD\s+)?(?<name>#{IDENTIFIER})/
    FOREIGN_KEY = /\AFOREIGN KEY \((?<columns>#{KEY_COLUMN}(?:,\s*#{KEY_COLUMN})*)\) REFERENCES (?<table>#{SchemaDiff::ObjectKey::NAME})/
    private_constant :IDENTIFIER, :INDEX_COLUMN, :UNIQUE_INDEX, :KEY_COLUMN, :FOREIGN_KEY

    # table and foreign_table: names; columns: referencing columns; enforced: false when only the name says so
    Relation = Data.define(:table, :columns, :foreign_table, :enforced, :required, :unique)

    # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database to describe
    # @param tables [Array<String>] Tables to describe, with the tables they connect to; empty for all
    # @param config [Configuration]
    def initialize(connection = BetterStructureSql.connection, tables: [], config: BetterStructureSql.configuration)
      @connection = connection
      @adapter = Adapters::Registry.adapter_for(connection, adapter_override: config.adapter)
      @selection = tables
      unknown = tables - all_tables.pluck(:name)
      raise Error, "Unknown table: #{unknown.join(', ')}" if unknown.any?
    end

    # @return [String] Markdown document
    def to_s
      <<~MARKDOWN
        # Schema map

        #{LEGEND}

        ## Tables (#{tables.size})

        #{tables.map { |table| "- #{table_line(table)}" }.join("\n")}
        #{enums_section}
        ## Relations

        #{diagram}
      MARKDOWN
    end

    private

    attr_reader :connection, :adapter

    def all_tables
      @all_tables ||= adapter.fetch_tables(connection).reject { |table| INTERNAL_TABLES.include?(table[:name]) }.sort_by { |table| table[:name] }
    end

    def tables
      @tables ||= @selection.empty? ? all_tables : selected_tables
    end

    # The tables asked for and their direct neighbours
    def selected_tables
      selection = @selection.to_set
      names = all_relations.each_with_object(selection.dup) do |relation, result|
        ends = [relation.table, relation.foreign_table]
        result.merge(ends) if ends.any? { |name| selection.include?(name) }
      end
      all_tables.select { |table| names.include?(table[:name]) }
    end

    def relations
      @relations ||= begin
        names = tables.to_set { |table| table[:name] }
        all_relations.select { |relation| names.include?(relation.table) && names.include?(relation.foreign_table) }
      end
    end

    def all_relations
      @all_relations ||= relations_by_table.values.flatten
    end

    def relations_by_table
      @relations_by_table ||= all_tables.to_h { |table| [table[:name], relations_of(table)] }
    end

    # Those of one column in the order of the columns, then those of several
    def relations_of(table)
      enforced = foreign_keys.fetch(table[:name], []).map { |columns, target| relation(table, columns, target, enforced: true) }
      single, composite = enforced.partition { |relation| relation.columns.one? }
      by_column = single.group_by { |relation| relation.columns.first }
      known = enforced.flat_map(&:columns).to_set
      table[:columns].pluck(:name).flat_map do |name|
        target = conventional_table(name) unless known.include?(name)
        target ? [relation(table, [name], target, enforced: false)] : by_column.fetch(name, [])
      end + composite
    end

    def relation(table, columns, foreign_table, enforced:)
      Relation.new(table: table[:name], columns:, foreign_table:, enforced:, required: !nullable_columns[table[:name]].intersect?(columns), unique: unique?(table, columns))
    end

    def nullable_columns
      @nullable_columns ||= all_tables.to_h { |table| [table[:name], table[:columns].select { |column| column[:nullable] }.to_set { |column| column[:name] }] }
    end

    # The table Rails' naming gives a column: account_id belongs to accounts
    def conventional_table(column_name)
      candidate = column_name.delete_suffix('_id').tableize if column_name.end_with?('_id')
      candidate if candidate && table_names.include?(candidate)
    end

    def table_names
      @table_names ||= all_tables.to_set { |table| table[:name] }
    end

    # @return [Hash<String, Set<Array(Array<String>, String)>>] Table => referencing columns and referenced table of each key
    def foreign_keys
      @foreign_keys ||= adapter.fetch_foreign_keys(connection).each_with_object({}) do |key, result|
        target = key[:columns] ? [key[:columns], key.values_at(:foreign_schema, :foreign_table).compact.join('.')] : parse_foreign_key(key[:definition])
        (result[key[:table]] ||= Set.new) << target
      end
    end

    def parse_foreign_key(definition)
      match = FOREIGN_KEY.match(definition)
      [names_in(match[:columns], KEY_COLUMN), names_in(match[:table], IDENTIFIER).join('.')]
    end

    # Whether no two rows have the same values in the columns: a key of some of them is enough
    def unique?(table, columns)
      @unique ||= Hash.new { |known, (name, set)| known[[name, set]] = unique_keys.fetch(name, []).any? { |key| (key - set).empty? } }
      @unique[[table[:name], columns]]
    end

    # @return [Hash<String, Array<Array<String>>>] Table => columns of each primary key, unique constraint and unique index
    def unique_keys
      @unique_keys ||= adapter.fetch_indexes(connection).each_with_object(declared_keys) do |index, result|
        columns = index[:definition][UNIQUE_INDEX, :columns]
        (result[index[:table]] ||= []) << names_in(columns, INDEX_COLUMN) if columns
      end
    end

    def declared_keys
      all_tables.to_h do |table|
        constraints = Array(table[:constraints]).select { |constraint| constraint[:type] == :unique }
        [table[:name], [table[:primary_key], *constraints.pluck(:columns)].compact_blank]
      end
    end

    # @param pattern [Regexp] What to find; its group, if it has one, is the name
    def names_in(sql, pattern)
      sql.scan(pattern).flatten.map { |name| SchemaDiff::ObjectKey.unquoted(name) }
    end

    def table_line(table)
      timestamps, columns = table[:columns].partition { |column| TIMESTAMPS.include?(column[:name]) }
      single, composite = relations_by_table[table[:name]].partition { |relation| relation.columns.one? }
      relations = single.group_by { |relation| relation.columns.first }
      parts = columns.map { |column| column_text(table, column, relations[column[:name]]) }
      parts << 'timestamps' if timestamps.size == TIMESTAMPS.size
      parts.concat(timestamps.map { |column| column_text(table, column, relations[column[:name]]) }) if timestamps.one?
      parts.concat(composite.map { |relation| composite_text(relation) })
      comment = table_comment(table[:name])

      "**#{text(table[:name])}**#{" (#{text(comment)})" if comment}: #{parts.join(', ')}"
    end

    def column_text(table, column, relations)
      name = column[:name]
      primary = Array(table[:primary_key]).include?(name)
      marks = [('*' if primary), ('!' unless column[:nullable] || primary), ('=' if !primary && unique?(table, [name]))].join
      return "#{text(name)}#{marks} #{text(column[:type])}" unless relations

      "#{text(name)}#{marks} #{relations.first.enforced ? '->' : '~>'} #{relations.map { |relation| text(relation.foreign_table) }.join(' and ')}"
    end

    def composite_text(relation)
      "(#{relation.columns.map { |name| text(name) }.join(', ')}) -> #{text(relation.foreign_table)}"
    end

    # What the database says, on one line and not as Markdown or HTML. The [] of an array type means nothing in either
    def text(value)
      value.squish.gsub(/[\\`*<]|\[(?!\])/) { |character| "\\#{character}" }
    end

    # The MySQL adapter has comments only inside the table's options, as SQL
    def table_comment(name)
      adapter.dialect == :mysql ? connection.table_comment(name).presence : table_comments[name]
    end

    def table_comments
      @table_comments ||= adapter.fetch_comments(connection).each_with_object({}) do |comment, result|
        result[comment[:object_name]] = comment[:comment] if comment[:object_type] == :table
      end
    end

    def enums_section
      enums = adapter.fetch_custom_types(connection).select { |type| type[:type] == 'enum' }
      return if enums.empty?

      "\n## Enums (#{enums.size})\n\n#{enums.map { |enum| "- **#{text(enum[:name])}**: #{enum[:values].map { |value| text(value) }.join(', ')}" }.join("\n")}\n"
    end

    def diagram
      return 'None' if relations.empty?
      return "#{relations.size} relations are too many for one diagram. Draw a part: rails db:schema:map TABLES=#{busiest_table}" if relations.size > MAX_DIAGRAM_RELATIONS

      "```mermaid\nerDiagram\n#{relations.map { |relation| "  #{diagram_line(relation)}" }.join("\n")}\n```"
    end

    def diagram_line(relation)
      one = relation.required ? '||' : '|o'
      many = relation.unique ? 'o|' : 'o{'
      line = relation.enforced ? '--' : '..'
      "#{relation.foreign_table.inspect} #{one}#{line}#{many} #{relation.table.inspect} : #{relation.columns.join(', ').inspect}"
    end

    def busiest_table
      relations.map(&:foreign_table).tally.max_by { |name, count| [count, name] }.first
    end
  end
end
