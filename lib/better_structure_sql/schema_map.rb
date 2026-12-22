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

    # A unique index of one column. A partial one does not make the column unique
    UNIQUE_COLUMN = /\ACREATE\s+UNIQUE\s+INDEX\s[^(]+\((#{SchemaDiff::ObjectKey::IDENTIFIER})\)(?!.*\sWHERE\s)/im
    private_constant :UNIQUE_COLUMN

    # table and foreign_table: names; column: referencing column; enforced: false when only the name says so
    Relation = Data.define(:table, :column, :foreign_table, :enforced, :required, :unique)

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

    # The selected tables and their direct neighbours
    def tables
      return all_tables if @selection.empty?

      names = @selection | all_relations.flat_map do |relation|
        ends = [relation.table, relation.foreign_table]
        ends.intersect?(@selection) ? ends : []
      end
      all_tables.select { |table| names.include?(table[:name]) }
    end

    def relations
      names = tables.to_set { |table| table[:name] }
      all_relations.select { |relation| names.include?(relation.table) && names.include?(relation.foreign_table) }
    end

    def all_relations
      @all_relations ||= all_tables.flat_map do |table|
        table[:columns].filter_map { |column| relation(table, column) }
      end
    end

    def relation(table, column)
      name = column[:name]
      foreign_table = foreign_keys[[table[:name], name]]
      target = foreign_table || conventional_table(name)
      return unless target

      Relation.new(table: table[:name], column: name, foreign_table: target, enforced: !foreign_table.nil?,
                   required: !column[:nullable], unique: unique?(table, name))
    end

    # The table Rails' naming gives a column: account_id belongs to accounts
    def conventional_table(column_name)
      candidate = column_name.delete_suffix('_id').tableize if column_name.end_with?('_id')
      candidate if candidate && table_names.include?(candidate)
    end

    def table_names
      @table_names ||= all_tables.to_set { |table| table[:name] }
    end

    # Single-column foreign keys: [table, column] => referenced table
    def foreign_keys
      @foreign_keys ||= adapter.fetch_foreign_keys(connection).each_with_object({}) do |key, result|
        columns, foreign_table = key[:definition] ? parse_foreign_key(key[:definition]) : key.values_at(:columns, :foreign_table)
        result[[key[:table], columns.first]] ||= foreign_table if columns.one?
      end
    end

    # PostgreSQL reports a foreign key as text: FOREIGN KEY (a, b) REFERENCES t(c, d) ...
    def parse_foreign_key(definition)
      columns, foreign_table = definition.match(/\AFOREIGN KEY \((.+?)\) REFERENCES ((?:"(?:[^"]|"")+"|[^\s(])+)/).captures
      [columns.scan(/"(?:[^"]|"")+"|[^,\s]+/).map { |name| unquote(name) }, unquote(foreign_table)]
    end

    def unique?(table, column)
      table[:primary_key] == [column] || unique_columns.include?([table[:name], column]) ||
        Array(table[:constraints]).any? { |constraint| constraint[:type] == :unique && constraint[:columns] == [column] }
    end

    # Columns with a unique index of their own
    def unique_columns
      @unique_columns ||= adapter.fetch_indexes(connection).filter_map do |index|
        column = index[:definition][UNIQUE_COLUMN, 1]
        [index[:table], unquote(column)] if column
      end.to_set
    end

    def unquote(name)
      name.match?(/\A["`]/) ? name[1...-1].gsub(/(["`])\1/, '\1') : name
    end

    def table_line(table)
      timestamps, columns = table[:columns].partition { |column| TIMESTAMPS.include?(column[:name]) }
      parts = columns.map { |column| column_text(table, column) }
      parts << 'timestamps' if timestamps.size == TIMESTAMPS.size
      parts.concat(timestamps.map { |column| column_text(table, column) }) if timestamps.one?
      comment = table_comment(table[:name])

      "**#{text(table[:name])}**#{" (#{text(comment)})" if comment}: #{parts.join(', ')}"
    end

    def column_text(table, column)
      name = column[:name]
      primary = Array(table[:primary_key]).include?(name)
      marks = [('*' if primary), ('!' unless column[:nullable] || primary), ('=' if !primary && unique?(table, name))].join
      relation = relations_by_column[[table[:name], name]]
      return "#{text(name)}#{marks} #{relation.enforced ? '->' : '~>'} #{text(relation.foreign_table)}" if relation

      "#{text(name)}#{marks} #{text(column[:type])}"
    end

    # What the database says, on one line and not as Markdown or HTML. The [] of an array type means nothing in either
    def text(value)
      value.squish.gsub(/[\\`*<]|\[(?!\])/) { |character| "\\#{character}" }
    end

    def relations_by_column
      @relations_by_column ||= all_relations.index_by { |relation| [relation.table, relation.column] }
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
      "#{relation.foreign_table.inspect} #{one}#{line}#{many} #{relation.table.inspect} : #{relation.column.inspect}"
    end

    def busiest_table
      relations.map(&:foreign_table).tally.max_by { |name, count| [count, name] }.first
    end
  end
end
