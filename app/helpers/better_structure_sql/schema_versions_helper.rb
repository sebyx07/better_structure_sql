# frozen_string_literal: true

module BetterStructureSql
  # View helper methods for schema versions display
  #
  # Provides formatting methods for rendering schema version attributes
  # in the web UI.
  module SchemaVersionsHelper
    # Label per output mode
    OUTPUT_MODES = { 'multi_file' => 'Multi-file', 'single_file' => 'Single file' }.freeze

    # Label per format type
    FORMAT_TYPES = { 'sql' => 'SQL', 'rb' => 'Ruby' }.freeze

    # Formats output mode as a tag
    #
    # @param mode [String] the output mode ('multi_file' or 'single_file')
    # @return [String] HTML-safe element
    def format_output_mode(mode)
      schema_tag(OUTPUT_MODES[mode])
    end

    # Formats format type as a tag
    #
    # @param format_type [String] the format type ('sql' or 'rb')
    # @return [String] HTML-safe element
    def format_type_badge(format_type)
      schema_tag(FORMAT_TYPES[format_type])
    end

    # Warns that what a page shows of a version is not what was stored
    #
    # @param id [Integer] ID of the version
    # @param consequence [String, nil] What the page did about it
    # @return [String] HTML-safe element
    def damaged_version_notice(id, consequence = nil)
      text = "Version ##{id} is damaged: its content does not match its hash. It may have been cut off."
      content_tag(:p, [text, consequence].compact.join(' '), class: 'notice')
    end

    # Renders the creation time as a machine-readable <time> element
    #
    # @param version [SchemaVersion] the schema version
    # @return [String] HTML-safe time element
    def schema_version_timestamp(version)
      time_tag(version.created_at, absolute_time(version))
    end

    # Renders how long ago a version was stored, with the exact time as its title
    #
    # @param version [SchemaVersion] the schema version
    # @return [String] HTML-safe time element
    def schema_version_age(version)
      time_tag(version.created_at, "#{time_ago_in_words(version.created_at)} ago", title: absolute_time(version))
    end

    # Renders one previous/next entry of the index pagination
    #
    # @param label [String] the link text
    # @param page [Integer] the page the entry points to
    # @param enabled [Boolean] false renders a disabled, non-link entry
    # @return [String] HTML-safe list item
    def pagination_item(label, page, enabled:)
      return content_tag(:li, label, class: 'disabled') unless enabled

      content_tag(:li, link_to(label, schema_versions_path(page:), class: 'button'))
    end

    private

    def absolute_time(version)
      version.created_at.strftime('%Y-%m-%d %H:%M:%S %Z')
    end

    # Stored values never reach the markup: unknown ones render as "Unknown"
    def schema_tag(label)
      content_tag(:span, label || 'Unknown', class: 'tag')
    end
  end
end
