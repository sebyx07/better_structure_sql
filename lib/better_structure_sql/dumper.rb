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

    def initialize(config = BetterStructureSql.configuration, connection = BetterStructureSql.connection)
      @config = config
      @connection = connection
      @adapter = Adapters::Registry.adapter_for(connection, adapter_override: config.adapter)
    end

    # Dumps database schema to configured output path
    #
    # @param store_version [Boolean, nil] Whether to store version (nil uses config default)
    # @return [String, Hash] Single file content or multi-file map
    # @raise [ConfigurationError] If configuration is invalid or output_path is a Ruby schema
    def dump(store_version: nil)
      config.validate!
      refuse_ruby_schema!

      writer = FileWriter.new(config)
      output = Instrumentation.instrument(:dump, output_path: config.output_path) do |event|
        writer.detect_output_mode(config.output_path) == :multi_file ? dump_multi_file(writer, event) : dump_single_file(writer, event)
      end
      store_schema_version if store_version?(store_version)
      output
    end

    private

    # validate! accepts such a path: versions of a schema.rb can be stored
    def refuse_ruby_schema!
      return unless config.output_path.end_with?('.rb')

      raise ConfigurationError, "config.output_path is #{config.output_path}, a Ruby schema that Rails writes. " \
                                'Set it to a .sql file or a directory to dump SQL'
    end

    def dump_single_file(writer, event)
      sections = build_sections
      event.update(layout: :single_file, objects: object_counts(sections), file_count: 1)
      extensions, sections = sections.partition { |section| section.directory == :extensions }
      header, search_path = [adapter.dump_header, search_path_statement].map { |sql| "\n\n#{sql}" if sql }

      "#{[header, *render(extensions), search_path, *render(sections)].join.sub(/\A\n+/, '')}\n".tap do |content|
        writer.write_single_file(config.output_path, content)
      end
    end

    def render(sections)
      sections.map { |section| section.to_sql(spacing: config.add_section_spacing) }
    end

    def dump_multi_file(writer, event)
      # Leave room for the INSERT and conflict lines in each file
      versions_per_file = [config.max_lines_per_file - MIGRATION_INSERT_OVERHEAD_LINES, 1].max
      sections = build_sections(migrations_per_insert: versions_per_file)
      header = [adapter.dump_header, search_path_statement].compact.join("\n\n")

      writer.write_multi_file(config.output_path, statements_by_directory(sections), header) do |file_map|
        event.update(layout: config.file_layout, objects: object_counts(sections), file_count: file_map.size)
        ManifestGenerator.new(config).generate(file_map) if config.generate_manifest
      end
    end

    def build_sections(**)
      adapter.with_dump_session(connection, config.search_path) do
        warn_about_undumped_objects
        SectionBuilder.new(config, connection, adapter, **).build
      end
    end

    # One line per dump; db:schema:doctor has the names and what to do about them
    def warn_about_undumped_objects
      types = adapter.fetch_undumped_objects(connection).pluck(:type) - Doctor::INTENDED_TYPES
      return if types.empty?

      kinds = types.tally.map { |type, count| "#{type} (#{count})" }.join(', ')
      Rails.logger&.warn("[BetterStructureSql] The dump leaves out: #{kinds}. Details: rails db:schema:doctor")
    end

    def statements_by_directory(sections)
      sections.group_by(&:directory).transform_values { |group| group.flat_map(&:statements) }
    end

    # Statements per section, for the dump event
    def object_counts(sections)
      sections.group_by(&:kind).transform_values { |group| group.sum { |section| section.statements.size } }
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
