# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates CREATE TABLE statements with columns and constraints
    #
    # Handles column definitions (identity, generated, collation), primary keys,
    # constraints and PostgreSQL partitioning; SQLite tables are replayed verbatim.
    # Statements that need the table to exist (column settings, NOT VALID constraints,
    # sequence ownership, partitions) follow the CREATE TABLE statement.
    class TableGenerator < Base
      # Generates CREATE TABLE statement
      #
      # @param table [Hash] Table metadata with columns and constraints
      # @return [String] SQL statement(s)
      def generate(table)
        return "#{table.fetch(:sql)};" if dialect == :sqlite

        partitions = Array(table[:partitions]).map { |partition| generate(partition) }
        not_valid = not_valid_constraint_statements(table)
        statements = [
          *parent_setting_statements(table, :during), create_table_statement(table), *parent_setting_statements(table, :after),
          *late_key_statements(table, :after_table), *column_setting_statements(table),
          *attach_partition_statement(table), *late_key_statements(table, :after_attach)
        ]
        # A partition created after a NOT VALID constraint would inherit it as valid
        statements.concat(not_valid) if partitions.empty?
        statements.concat(identity_sequence_statements(table), owned_sequence_statements(table), partitions)
        statements.concat(not_valid) if partitions.any?
        statements.join("\n\n")
      end

      private

      # Build the CREATE TABLE statement itself
      #
      # SQLite tables are emitted as stored in sqlite_master (:sql): only that
      # statement carries AUTOINCREMENT, WITHOUT ROWID, STRICT, collations,
      # unnamed CHECKs and inline foreign keys, and replaying it keeps
      # sqlite_master identical after a load.
      #
      # @param table [Hash] Table metadata
      # @return [String] CREATE TABLE statement
      def create_table_statement(table)
        return create_partition_statement(table) if table[:partition_of] && !table[:attached]
        return create_typed_table_statement(table) if table[:of_type]

        lines = ["#{create_table_prefix(table)} ("]
        lines << build_table_contents(table)
        lines << ")#{inherits_clause(table)}#{partition_by_clause(table)}#{storage_clauses(table)}#{table_options(table)};"
        statement = lines.join("\n")
        dialect == :mysql ? mysql_statement(statement, table) : statement
      end

      # @param statement [String] CREATE TABLE statement with its COMMENT clauses
      # @param table [Hash] Table metadata with :settings (session variables the statement needs)
      # @return [String] Statement as configured
      def mysql_statement(statement, table)
        statement = adapter.without_comments(statement) unless config.include_comments
        adapter.in_session(statement, table.fetch(:settings, {}))
      end

      # @param table [Hash] Table metadata with optional :unlogged
      # @return [String] CREATE [UNLOGGED] TABLE IF NOT EXISTS <name>
      def create_table_prefix(table)
        "CREATE #{'UNLOGGED ' if table[:unlogged]}TABLE IF NOT EXISTS #{quote_identifier(table[:name])}"
      end

      # Build INHERITS clause for a PostgreSQL inheritance child
      #
      # @param table [Hash] Table metadata with optional :parents (:schema and :name of each)
      # @return [String] INHERITS clause or empty string
      def inherits_clause(table)
        parents = Array(table[:parents]).map { |parent| qualified_identifier(parent[:schema], parent[:name]) }
        parents.any? ? " INHERITS (#{parents.join(', ')})" : ''
      end

      # Build USING and WITH (...) clauses for the PostgreSQL access method and storage parameters
      #
      # @param table [Hash] Table metadata with optional :access_method and :storage_parameters (e.g. "fillfactor=70")
      # @return [String] Clauses or empty string
      def storage_clauses(table)
        using = " USING #{quote_identifier(table[:access_method])}" if table[:access_method]
        with = " WITH (#{table[:storage_parameters]})" if table[:storage_parameters]
        "#{using}#{with}"
      end

      # Build MySQL table options (storage engine, default collation, ...) and partitioning
      #
      # Without them the loaded table takes the server/database defaults, which
      # changes every column whose collation was the table default.
      #
      # @param table [Hash] Table metadata with optional :engine, :collation, :options and :partitioning
      # @return [String] Table options or empty string
      def table_options(table)
        return '' unless table[:engine]

        options = ["ENGINE=#{table[:engine]}", "DEFAULT COLLATE=#{table[:collation]}", table[:options]].compact.join(' ')
        [" #{options}", table[:partitioning]].compact.join("\n")
      end

      # Build CREATE TABLE ... PARTITION OF for a partition
      #
      # Columns come from the parent; only the partition's own keys and constraints are listed.
      #
      # @param table [Hash] Partition metadata
      # @return [String] CREATE TABLE statement
      def create_partition_statement(table)
        "#{create_table_prefix(table)} PARTITION OF #{parent_identifier(table)}#{optional_list(build_key_clauses(table))} " \
          "#{table[:partition_bound]}#{partition_by_clause(table)}#{storage_clauses(table)};"
      end

      # Build ALTER TABLE ... ATTACH PARTITION for a partition PARTITION OF cannot recreate
      #
      # @param table [Hash] Table metadata
      # @return [String, nil] ALTER TABLE statement
      def attach_partition_statement(table)
        return unless table[:attached]

        "ALTER TABLE ONLY #{parent_identifier(table)} ATTACH PARTITION #{quote_identifier(table[:name])} #{table[:partition_bound]};"
      end

      def parent_identifier(table)
        qualified_identifier(table[:partition_of_schema], table[:partition_of])
      end

      # Build CREATE TABLE ... OF for a table of a composite type
      #
      # Column names and types come from the type; only the columns with options are listed.
      #
      # @param table [Hash] Table metadata with :of_type
      # @return [String] CREATE TABLE statement
      def create_typed_table_statement(table)
        columns = table[:columns].filter_map do |column|
          options = column_options(column)
          "#{quote_identifier(column[:name])} WITH OPTIONS #{options.join(' ')}" if options.any?
        end

        "#{create_table_prefix(table)} OF #{table[:of_type]}#{optional_list(columns + build_key_clauses(table))}" \
          "#{partition_by_clause(table)}#{storage_clauses(table)};"
      end

      # @param clauses [Array<String>] Column or constraint clauses
      # @return [String] Parenthesized list, empty without clauses
      def optional_list(clauses)
        clauses.any? ? " (\n#{clauses.map { |clause| indent(clause) }.join(",\n")}\n)" : ''
      end

      # Build PARTITION BY clause for partitioned tables
      #
      # @param table [Hash] Table metadata
      # @return [String] PARTITION BY clause or empty string
      def partition_by_clause(table)
        table[:partition_key] ? " PARTITION BY #{table[:partition_key]}" : ''
      end

      # Build table contents (columns, primary key, constraints)
      #
      # @param table [Hash] Table metadata
      # @return [String] Formatted table contents
      def build_table_contents(table)
        column_defs = build_column_definitions(table) + build_key_clauses(table)
        column_defs.concat(Array(table[:other_items]))

        column_defs.map { |def_line| indent(def_line) }.join(",\n")
      end

      # Build the primary key and constraint clauses
      #
      # @param table [Hash] Table metadata
      # @return [Array<String>] Clauses
      def build_key_clauses(table)
        [*(build_primary_key_clause(table) if table[:primary_key]&.any? && !table[:primary_key_added]), *build_constraints_clauses(table)]
      end

      # Build column definitions
      #
      # @param table [Hash] Table metadata
      # @return [Array<String>] Array of column definition strings
      def build_column_definitions(table)
        table[:columns].map { |col| column_definition(col, table) }
      end

      # Build primary key clause
      #
      # The constraint name is only spelled out when it differs from PostgreSQL's
      # default "<table>_pkey".
      #
      # @param table [Hash] Table metadata
      # @return [String] PRIMARY KEY clause
      def build_primary_key_clause(table)
        clause = primary_key_definition(table)
        name = table[:primary_key_name]
        return clause if name.nil? || name == "#{table[:name]}_pkey"

        "CONSTRAINT #{quote_identifier(name)} #{clause}"
      end

      # :primary_key_definition has what the column names do not say (index options, prefix lengths, ...)
      def primary_key_definition(table)
        table[:primary_key_definition] || "PRIMARY KEY (#{quote_identifier_list(table[:primary_key])})"
      end

      # Build constraints clauses (NOT VALID constraints and late keys are added after the table)
      #
      # @param table [Hash] Table metadata
      # @return [Array<String>] Array of constraint definition strings
      def build_constraints_clauses(table)
        Array(table[:constraints]).reject { |constraint| not_valid?(constraint) || constraint[:added] }
                                  .map { |constraint| constraint_definition(constraint) }
      end

      # Build ALTER TABLE statements for NOT VALID constraints
      #
      # PostgreSQL ignores NOT VALID inside CREATE TABLE, so these must be added afterwards.
      #
      # @param table [Hash] Table metadata
      # @return [Array<String>] ALTER TABLE statements
      def not_valid_constraint_statements(table)
        Array(table[:constraints]).select { |constraint| not_valid?(constraint) }.map { |constraint| add_constraint(table, constraint) }
      end

      # Build ALTER TABLE statements for the keys that CREATE TABLE cannot hold
      #
      # @param table [Hash] Table metadata
      # @param position [Symbol] :after_table or :after_attach
      # @return [Array<String>] ALTER TABLE statements
      def late_key_statements(table, position)
        keys = Array(table[:constraints]).select { |constraint| constraint[:added] == position }.map { |constraint| add_constraint(table, constraint) }
        return keys unless table[:primary_key_added] == position

        [add_constraint(table, name: table[:primary_key_name], definition: primary_key_definition(table)), *keys]
      end

      def add_constraint(table, constraint)
        "ALTER TABLE #{quote_identifier(table[:name])} ADD #{constraint_definition(constraint)};"
      end

      # Build ALTER SEQUENCE statements for what an identity clause cannot say: another type than the one of
      # the column, another persistence than the one of the table
      #
      # RESTART moves the new sequence to its new start.
      #
      # @param table [Hash] Table metadata
      # @return [Array<String>] ALTER SEQUENCE statements
      def identity_sequence_statements(table)
        [*table[:columns], *table[:column_settings]].filter_map { |column| column.dig(:identity, :altered_sequence) }.flat_map do |sequence|
          changes = []
          changes << "AS #{sequence[:data_type]} #{SequenceGenerator.new(config, adapter).options(sequence).join(' ')} RESTART" if sequence[:data_type]
          changes << "SET #{sequence[:persistence]}" if sequence[:persistence]
          changes.map { |change| "ALTER SEQUENCE #{quote_identifier(sequence[:name])} #{change};" }
        end
      end

      # Build ALTER SEQUENCE ... OWNED BY statements for the sequences that have a statement of their own
      #
      # @param table [Hash] Table metadata
      # @return [Array<String>] ALTER SEQUENCE statements
      def owned_sequence_statements(table)
        return [] unless config.include_sequences

        Array(table[:owned_sequences]).map do |owned|
          "ALTER SEQUENCE #{quote_identifier(owned[:sequence])} " \
            "OWNED BY #{quote_identifier(table[:name])}.#{quote_identifier(owned[:column])};"
        end
      end

      def not_valid?(constraint)
        constraint[:validated] == false
      end

      # Build one column definition
      #
      # The collation is omitted when it is the table's default collation.
      #
      # @param column [Hash] Column metadata
      # @param table [Hash] Table metadata (for its default :collation)
      # @return [String] Column definition
      def column_definition(column, table)
        parts = [quote_identifier(column[:name]), column[:serial] || column[:type]]

        parts << "COLLATE #{column[:collation]}" if column[:collation] && column[:collation] != table[:collation]
        parts << generated_clause(column[:generated]) if column[:generated]
        parts.concat(column_options(column))
        parts << 'AUTO_INCREMENT' if column[:auto_increment]
        parts << "ON UPDATE #{column[:on_update]}" if column[:on_update]
        parts << identity_clause(column[:identity]) if column[:identity]
        # MySQL: remaining clauses as the server prints them
        parts << column[:attributes] if column[:attributes]

        parts.join(' ')
      end

      # @param column [Hash] Column metadata; its :default is SQL, never a raw value. NOT NULL is left out
      #   when :not_null says it is :inherited. A :serial type stands for both, unless the constraint has a name of its own
      # @return [Array<String>] NOT NULL and DEFAULT clauses
      def column_options(column)
        return [(not_null_clause(column) if column.dig(:not_null, :name))].compact if column[:serial]

        [(not_null_clause(column) unless column[:nullable] || column.dig(:not_null, :inherited)), ("DEFAULT #{column[:default]}" if column[:default])].compact
      end

      # @param column [Hash] Column metadata with optional :not_null (:name, :no_inherit, PostgreSQL 18+)
      # @return [String] NOT NULL clause
      def not_null_clause(column)
        name, no_inherit = column[:not_null]&.values_at(:name, :no_inherit)
        "#{"CONSTRAINT #{quote_identifier(name)} " if name}NOT NULL#{' NO INHERIT' if no_inherit}"
      end

      # Build ALTER TABLE statements for the column settings CREATE TABLE does not carry
      #
      # @param table [Hash] Table metadata with optional :column_settings
      # @return [Array<String>] ALTER TABLE statements
      def column_setting_statements(table)
        [*table[:column_settings], *typed_identities(table)].flat_map do |settings|
          settings.except(:column).map { |setting, value| alter_column(quote_identifier(table[:name]), settings[:column], setting, value) }
        end
      end

      # CREATE TABLE ... OF refuses an identity column, ALTER TABLE does not
      def typed_identities(table)
        table[:of_type] ? table[:columns].select { |column| column[:identity] }.map { |column| { column: column[:name], identity: column[:identity] } } : []
      end

      # Build ALTER TABLE statements for the parents of an inheritance child that disagree about a column
      #
      # @param table [Hash] Table metadata with optional :parent_settings
      # @param moment [Symbol] :during or :after the creation of the child
      # @return [Array<String>] ALTER TABLE statements
      def parent_setting_statements(table, moment)
        Array(table[:parent_settings]).map do |parent|
          alter_column(qualified_identifier(parent[:schema], parent[:name]), parent[:column], parent[:setting], parent[moment])
        end
      end

      # ONLY: the partitions and children that exist already keep what they have
      def alter_column(table, column, setting, value)
        "ALTER TABLE ONLY #{table} ALTER COLUMN #{quote_identifier(column)} #{column_setting_action(setting, value)};"
      end

      def column_setting_action(setting, value)
        case setting
        when :default then value ? "SET DEFAULT #{value}" : 'DROP DEFAULT'
        when :expression then "SET EXPRESSION AS (#{value})"
        when :nullable then value ? 'DROP NOT NULL' : 'SET NOT NULL'
        when :identity then "ADD #{identity_clause(value)}"
        when :storage then "SET STORAGE #{value}"
        when :compression then "SET COMPRESSION #{value}"
        when :statistics then "SET STATISTICS #{value}"
        when :options then "SET (#{value})"
        else raise ArgumentError, "Unknown column setting: #{setting}"
        end
      end

      # Build GENERATED ALWAYS AS (...) clause for generated columns
      #
      # @param generated [Hash] Generated column metadata with :expression and :kind
      # @return [String] Generated column clause
      def generated_clause(generated)
        "GENERATED ALWAYS AS (#{generated[:expression]}) #{generated[:kind]}"
      end

      # Build GENERATED ... AS IDENTITY clause with sequence options
      #
      # @param identity [Hash] Identity metadata with :generation and sequence options
      # @return [String] Identity clause
      def identity_clause(identity)
        options = SequenceGenerator.new(config, adapter).options(identity)
        options.unshift("SEQUENCE NAME #{quote_identifier(identity[:sequence_name])}") if identity[:sequence_name]
        "GENERATED #{identity[:generation]} AS IDENTITY#{" (#{options.join(' ')})" if options.any?}"
      end

      def constraint_definition(constraint)
        "CONSTRAINT #{quote_identifier(constraint[:name])} #{constraint[:definition]}"
      end
    end
  end
end
