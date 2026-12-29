# frozen_string_literal: true

module BetterStructureSql
  # View helper methods for the changes SchemaDiff finds
  #
  # What a page shows is bounded, whatever the schemas hold: changes per object
  # type, risks per change, the length of names, and lines and bytes of line diffs.
  module CompareHelper
    include SchemaVersionsHelper

    # Actions and risk labels in the order they are counted, the worst first
    COUNTED = %i[destructive security added changed removed].freeze
    # Changes listed per object type
    MAX_CHANGES_PER_TYPE = 200
    # Risks listed per change
    MAX_RISKS_PER_CHANGE = 10
    # Characters shown of a name or a reason; a longer name does not fit into a URL either
    MAX_NAME_LENGTH = 500
    # Lines compared on one page, old and new ones together
    MAX_DIFF_LINES = 10_000
    # Bytes compared on one page (1MB), for schemas with very long lines
    MAX_DIFF_SIZE = 1.megabyte
    # Changes shown unfolded when there are no more than this
    MAX_UNFOLDED = 20
    # Object types whose name says nothing in another version
    WITHOUT_HISTORY = [
      'file', SchemaDiff::ObjectKey::MIGRATIONS, SchemaDiff::ObjectKey::UNKNOWN, SchemaDiff::TriggerOrder::OBJECT_TYPE
    ].freeze

    # A change as a page lists it: the id of its element, and its risks, worked out once
    Item = Data.define(:id, :change, :risks) do
      # @return [Array<Symbol>] Action and risks
      def labels
        [change.action, *risks.map(&:label).uniq]
      end
    end

    # What is left of the line diffs one page may show
    DiffRoom = Struct.new(:lines, :bytes) do
      # @param change [SchemaDiff::Change]
      # @return [Boolean] Whether the line diff of the change fits; takes its share if so
      def take?(change)
        texts = [change.old_sql, change.new_sql].compact
        lines_left = lines - texts.sum { |sql| sql.count("\n") + 1 }
        bytes_left = bytes - texts.sum(&:bytesize)
        return false if lines_left.negative? || bytes_left.negative?

        self.lines = lines_left
        self.bytes = bytes_left
        true
      end
    end

    # @param changes [Array<SchemaDiff::Change>]
    # @return [Array<Item>]
    def change_items(changes)
      changes.map.with_index(1) { |change, number| Item.new(id: "change-#{number}", change:, risks: change.risks) }
    end

    # @return [DiffRoom] Room of an empty page
    def diff_room
      DiffRoom.new(MAX_DIFF_LINES, MAX_DIFF_SIZE)
    end

    # Counts changes by action and by risk
    #
    # @param items [Array<Item>]
    # @return [String] HTML-safe list
    def change_counts(items)
      counts = items.flat_map(&:labels).tally
      entries = COUNTED.filter_map do |label|
        content_tag(:li, "#{delimited(counts[label])} #{label}", class: label) if counts[label]
      end
      content_tag(:ul, safe_join(entries), class: 'counts')
    end

    # Renders the action and the risks of a change as labels
    #
    # @param item [Item]
    # @return [String] HTML-safe elements
    def change_tags(item)
      safe_join(item.labels.map { |label| content_tag(:span, label, class: "tag #{label}") }, ' ')
    end

    # @param change [SchemaDiff::Change]
    # @return [String] HTML-safe element
    def change_name(change)
      content_tag(:code, truncate(change.name, length: MAX_NAME_LENGTH))
    end

    # Lists what changes are known to cost, each entry linked to its change
    #
    # @param items [Array<Item>]
    # @return [String] HTML-safe list
    def risk_list(items)
      content_tag(:ul, safe_join(items.flat_map { |item| risk_entries(item) }), class: 'risks')
    end

    # @param change [SchemaDiff::Change]
    # @return [Boolean] Whether the history page can find the object by its name
    def change_has_history?(change)
      WITHOUT_HISTORY.exclude?(change.object_type) && change.name.length <= MAX_NAME_LENGTH
    end

    # Renders the line diff of one object, or says that the page has no room for it
    #
    # @param change [SchemaDiff::Change]
    # @param room [DiffRoom] Room left on the page
    # @return [String] HTML-safe element
    def line_diff(change, room)
      return content_tag(:p, 'Line diff left out: too long for this page.', class: 'notice') unless room.take?(change)

      lines = change.hunks.flat_map do |hunk|
        header = content_tag(:span, hunk.header, class: 'hunk') if change.action == :changed
        [header, *hunk.lines.map { |line| diff_line(line) }].compact
      end
      diff = content_tag(:pre, safe_join(lines, "\n"), class: 'diff', tabindex: 0)
      safe_join([reordered_text_notice([change.old_sql, change.new_sql].join("\n")), diff])
    end

    private

    def risk_entries(item)
      subject = safe_join([item.change.object_type, ' ', link_to(change_name(item.change), "##{item.id}"), ': '])
      entries = item.risks.first(MAX_RISKS_PER_CHANGE).map do |risk|
        label = content_tag(:span, risk.label, class: "tag #{risk.label}")
        content_tag(:li, safe_join([label, ' ', subject, truncate(risk.reason, length: MAX_NAME_LENGTH)]))
      end
      left_out = item.risks.size - entries.size
      entries << content_tag(:li, safe_join([subject, "#{delimited(left_out)} more"])) if left_out.positive?
      entries
    end

    # The sign is part of the text: colour alone is not enough, and a copied diff keeps it
    def diff_line(line)
      content_tag(:span, "#{SchemaDiff::Change::PREFIXES.fetch(line.kind)}#{line.line}", class: "line #{line.kind}")
    end
  end
end
