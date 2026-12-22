# frozen_string_literal: true

module BetterStructureSql
  # Dumps a database schema to the configured output path
  #
  # {SectionBuilder} reads the database; this class renders its sections as one
  # SQL file or a directory of files, and optionally stores a schema version.
  class Dumper
    # Lines an INSERT statement adds around its list of versions
    MIGRATION_INSERT_OVERHEAD_LINES = 3

    attr_reader :config, :connection, :adapter

    def initialize(config = BetterStructureSql.configuration, connection = ActiveRecord::Base.connection)
      @config = config
      @connection = connection
      @adapter = Adapters::Registry.adapter_for(connection, adapter_override: config.adapter)
    end

    # Dumps database schema to configured output path
    #
    # @param store_version [Boolean, nil] Whether to store version (nil uses config default)
    # @return [String, Hash] Single file content or multi-file map
    # @raise [Error] If configuration is invalid
    def dump(store_version: nil)
      config.validate!

      writer = FileWriter.new(config)
      output = writer.detect_output_mode(config.output_path) == :multi_file ? dump_multi_file(writer) : dump_single_file(writer)
      store_schema_version if store_version?(store_version)
      output
    end

    private

    def dump_single_file(writer)
      extensions, sections = build_sections.partition { |section| section.directory == :extensions }
      # The trailing empty block ends the file with a newline
      blocks = [adapter.dump_header, *extensions.map(&:to_sql), search_path_statement, *sections.map(&:to_sql), '']

      Formatter.new(config).format(blocks.compact.join("\n\n")).tap do |content|
        writer.write_single_file(config.output_path, content)
      end
    end

    def dump_multi_file(writer)
      # Leave room for the INSERT and conflict lines in each file
      versions_per_file = [config.max_lines_per_file - MIGRATION_INSERT_OVERHEAD_LINES, 1].max
      sections = build_sections(migrations_per_insert: versions_per_file)
      header = [adapter.dump_header, search_path_statement].compact.join("\n\n")

      writer.write_multi_file(config.output_path, statements_by_directory(sections), header).tap do |file_map|
        writer.write_manifest(config.output_path, (ManifestGenerator.new(config).generate(file_map) if config.generate_manifest))
      end
    end

    def build_sections(**)
      SectionBuilder.new(config, connection, adapter, **).build
    end

    def statements_by_directory(sections)
      sections.group_by(&:directory).transform_values { |group| group.flat_map(&:statements).map(&:sql) }
    end

    def search_path_statement
      adapter.search_path_statement(config.search_path)
    end

    # Whether this dump should also store a schema version (nil defers to configuration)
    def store_version?(requested)
      config.enable_schema_versions && (requested.nil? || requested)
    end

    # Stores the schema that was just written; failures propagate so they are never mistaken for success
    def store_schema_version
      SchemaVersions.store_current(connection, config:)
    end
  end
end
