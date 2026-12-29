# frozen_string_literal: true

module BetterStructureSql
  # View helper methods for schema versions display
  #
  # Provides formatting methods for rendering schema version attributes
  # in the web UI.
  #
  # The pages are in English, and Rails' helpers for numbers, sizes, plurals and ages
  # speak the language of the application, which may not even have English: "3 Tage ago",
  # and 4.669 for 4,669. So none of them is used here or in the views.
  module SchemaVersionsHelper
    # Label per output mode
    OUTPUT_MODES = { 'multi_file' => 'Multi-file', 'single_file' => 'Single file' }.freeze

    # Label per format type
    FORMAT_TYPES = { 'sql' => 'SQL', 'rb' => 'Ruby' }.freeze

    # Embeddings, overrides and isolates. Right-to-left names need none of them
    BIDI_CONTROLS = [*0x202A..0x202E, *0x2066..0x2069].map { |code| [code].pack('U') }.freeze
    private_constant :BIDI_CONTROLS

    # Seconds in the units an age is given in
    AGE_UNITS = { year: 1.year, month: 1.month, day: 1.day, hour: 1.hour, minute: 1.minute }.transform_values(&:to_i).freeze
    private_constant :AGE_UNITS

    # @param number [Integer, nil]
    # @return [String] The number with a comma between thousands
    def delimited(number)
      number.to_s.gsub(/(?<=\d)(?=(?:\d{3})+\z)/, ',')
    end

    # @param number [Integer]
    # @param noun [String] Singular of a noun whose plural ends in "s"
    # @return [String] For example "1 file" or "1,200 files"
    def counted(number, noun)
      "#{delimited(number)} #{noun}#{'s' unless number == 1}"
    end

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

    # Warns of characters that reorder the line they are in without being shown ("Trojan Source", CVE-2021-42574)
    #
    # @param sql [String] SQL shown on the page
    # @return [String, nil] HTML-safe element
    def reordered_text_notice(sql)
      # Not a regular expression: slower, and it refuses bytes that are not UTF-8
      return if BIDI_CONTROLS.none? { |character| sql.include?(character) }

      content_tag(:p, 'This SQL contains invisible characters that reorder what you see: the database may run something ' \
                      'else than it seems to say. Look at it in an editor that shows them (U+202A to U+202E, U+2066 to U+2069).',
                  class: 'notice warning')
    end

    # Renders the creation time as a machine-readable <time> element
    #
    # @param version [SchemaVersion] the schema version
    # @return [String] HTML-safe time element
    def schema_version_timestamp(version)
      time_tag(version.created_at, absolute_time(version))
    end

    # Renders how long ago a version was stored, in whole units, with the exact time as its title
    #
    # @param version [SchemaVersion] the schema version
    # @return [String] HTML-safe time element
    def schema_version_age(version)
      seconds = Time.current - version.created_at
      unit, length = AGE_UNITS.find { |_, unit_length| seconds >= unit_length }
      age = unit ? "#{counted((seconds / length).floor, unit)} ago" : 'just now'
      time_tag(version.created_at, age, title: absolute_time(version))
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
