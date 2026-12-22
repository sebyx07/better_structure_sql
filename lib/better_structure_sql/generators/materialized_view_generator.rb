# frozen_string_literal: true

module BetterStructureSql
  module Generators
    # Generates CREATE MATERIALIZED VIEW statements for PostgreSQL
    #
    # The view is populated when the dump is loaded, even if it never was in the dumped database:
    # an unpopulated view cannot be read, nor refreshed CONCURRENTLY. Only a view whose query fails on
    # the empty tables stays unpopulated ({SchemaLoader}).
    class MaterializedViewGenerator < Base
      # Generates the statements that create a materialized view with its settings, indexes and statistics
      #
      # @param matview [Hash] Materialized view metadata
      # @return [String] SQL statement(s)
      def generate(matview)
        definition = matview[:definition].strip

        # Ensure definition ends with semicolon
        definition += ';' unless definition.end_with?(';')

        name = qualified_identifier(matview[:schema], matview[:name])
        output = ["CREATE MATERIALIZED VIEW IF NOT EXISTS #{name}#{storage_clauses(matview)} AS", definition]
        output.concat(column_settings(name, matview[:column_settings]))

        # Add indexes if present
        if matview[:indexes].present?
          output << ''
          output.concat(matview[:indexes].map { |index| IndexGenerator.new(config, adapter).generate(index) })
        end
        output << "ALTER MATERIALIZED VIEW #{name} CLUSTER ON #{quote_identifier(matview[:cluster_index])};" if matview[:cluster_index]
        output.concat(Array(matview[:statistics]).map { |statistics| StatisticsGenerator.new(config, adapter).generate(statistics) })

        output << comment_statement(name, matview[:comment]) if matview[:comment] && config.include_comments

        output.join("\n")
      end

      private

      # @param matview [Hash] Materialized view metadata with optional :access_method and :storage_parameters
      # @return [String] USING and WITH clauses, or an empty string
      def storage_clauses(matview)
        using = " USING #{quote_identifier(matview[:access_method])}" if matview[:access_method]
        with = " WITH (#{matview[:storage_parameters]})" if matview[:storage_parameters]
        "#{using}#{with}"
      end

      # @param name [String] Quoted name of the materialized view
      # @param settings [Array<Hash>, nil] :column with any of :storage, :compression, :statistics and :options
      # @return [Array<String>] One statement per setting
      def column_settings(name, settings)
        Array(settings).flat_map do |setting|
          changes = []
          changes << "SET STORAGE #{setting[:storage]}" if setting[:storage]
          changes << "SET COMPRESSION #{setting[:compression]}" if setting[:compression]
          changes << "SET STATISTICS #{setting[:statistics]}" if setting[:statistics]
          changes << "SET (#{setting[:options]})" if setting[:options]
          changes.map { |change| "ALTER MATERIALIZED VIEW #{name} ALTER COLUMN #{quote_identifier(setting[:column])} #{change};" }
        end
      end

      # COMMENT ON MATERIALIZED VIEW statement
      #
      # The comments section leaves materialized views out, so their comment is emitted with the view.
      #
      # @param name [String] Quoted name of the materialized view
      # @param comment [String] Comment text
      # @return [String] SQL statement
      def comment_statement(name, comment)
        "COMMENT ON MATERIALIZED VIEW #{name} IS '#{comment.gsub("'", "''")}';"
      end
    end
  end
end
