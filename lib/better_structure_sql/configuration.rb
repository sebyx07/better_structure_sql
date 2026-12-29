# frozen_string_literal: true

module BetterStructureSql
  # Configuration management for BetterStructureSql
  #
  # Provides centralized settings for dump behavior, feature toggles,
  # file output options, and schema versioning settings.
  class Configuration
    # How a multi-file dump is split: files of about max_lines_per_file lines, or one file per object
    FILE_LAYOUTS = %i[chunked per_object].freeze

    # Database families the gem reads; :auto detects it from the connection
    ADAPTERS = %i[auto postgresql mysql sqlite].freeze

    # Options that are either true or false. sort_tables has no effect: tables are always sorted by name. It is
    # accepted because the installer of 0.1 to 0.3 wrote it, and without it those applications would not boot
    TOGGLES = %i[
      replace_default_dump
      replace_default_load
      include_extensions
      include_functions
      include_triggers
      include_views
      include_materialized_views
      include_rules
      include_policies
      include_events
      include_comments
      include_domains
      include_sequences
      include_custom_types
      enable_schema_versions
      add_section_spacing
      sort_tables
      generate_manifest
    ].freeze

    attr_accessor(*TOGGLES, :search_path, :schemas, :indent_size, :max_lines_per_file, :overflow_threshold, :schema_versions_limit)

    attr_reader :output_path, :file_layout, :adapter

    # Sets the output path for schema dump
    #
    # @param value [String, Pathname] Path to output file or directory
    # @return [String] The configured path as a string
    def output_path=(value)
      @output_path = value.to_s
    end

    # Sets how a multi-file dump is split
    #
    # @param value [Symbol, String] One of FILE_LAYOUTS
    # @return [Symbol]
    def file_layout=(value)
      @file_layout = symbolize(value)
    end

    # Sets the database family
    #
    # @param value [Symbol, String] One of ADAPTERS
    # @return [Symbol]
    def adapter=(value)
      @adapter = symbolize(value)
    end

    def initialize
      @output_path = 'db/structure.sql'
      @search_path = '"$user", public'
      @replace_default_dump = false
      @replace_default_load = false
      @include_extensions = true
      @include_functions = true
      @include_triggers = true
      @include_views = true
      @include_materialized_views = true
      @include_rules = true
      @include_policies = true
      @include_events = true
      @include_comments = true
      @include_domains = true
      @include_sequences = true
      @include_custom_types = true
      @enable_schema_versions = false
      @schema_versions_limit = 10
      @schemas = ['public']
      @indent_size = 2
      @add_section_spacing = true
      @sort_tables = true
      @max_lines_per_file = 500
      @overflow_threshold = 1.1
      @generate_manifest = true
      @file_layout = :chunked
      @adapter = :auto
    end

    # Validates configuration settings
    #
    # @raise [ConfigurationError] Naming the first invalid option, what it accepts and its value
    # @return [void]
    def validate!
      check(:output_path, 'cannot be blank (use a path such as "db/structure.sql")') { |path| !path.strip.empty? }
      check(:search_path, %q{cannot be blank (use a string such as '"$user", public')}) { |path| path.is_a?(String) && !path.strip.empty? }
      check(:schemas, 'must be ["public"], the only PostgreSQL schema a dump contains') { |schemas| Array(schemas).map(&:to_s) == ['public'] }
      check(:adapter, one_of(ADAPTERS)) { |adapter| ADAPTERS.include?(adapter) }
      check(:file_layout, one_of(FILE_LAYOUTS)) { |layout| FILE_LAYOUTS.include?(layout) }
      check(:indent_size, 'must be a positive integer (typically 2 or 4)') { |size| positive_integer?(size) }
      check(:max_lines_per_file, 'must be a positive integer (recommended: 500-1000)') { |lines| positive_integer?(lines) }
      check(:overflow_threshold, 'must be >= 1.0 and finite (1.1 lets a file grow 10% past max_lines_per_file)') { |ratio| growth_ratio?(ratio) }
      check(:schema_versions_limit, 'must be a non-negative integer (0 keeps every version)') { |limit| limit.is_a?(Integer) && !limit.negative? }
      TOGGLES.each { |toggle| check(toggle, 'must be true or false') { |value| value.equal?(true) || value.equal?(false) } }
    end

    private

    # Environment variables and YAML give strings, so 'mysql' means :mysql
    def symbolize(value) = value.is_a?(String) ? value.to_sym : value

    def check(option, requirement)
      value = public_send(option)
      raise ConfigurationError, "config.#{option} #{requirement}, got #{value.inspect}" unless yield(value)
    end

    def one_of(values) = "must be one of #{values.map(&:inspect).join(', ')}"

    def positive_integer?(value) = value.is_a?(Integer) && value.positive?

    def growth_ratio?(value) = value.is_a?(Numeric) && value.real? && value.finite? && value >= 1
  end
end
