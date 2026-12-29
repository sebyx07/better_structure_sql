# frozen_string_literal: true

require_relative '../sql_lexer'

module BetterStructureSql
  class SchemaMerge
    # Writes two versions the way git shows a conflict
    module Markers
      MARKER = /^(<<<<<<<|=======|>>>>>>>)(?: |\r?$)/n
      # Alone, "=======" may underline something
      EDGES = %w[<<<<<<< >>>>>>>].freeze
      private_constant :MARKER, :EDGES

      # Whether somebody left the markers of a conflict in a file. A line of a string or a function may look like one,
      # as in a quoted mail (">>>>>>> forwarded"). There it takes all three: git writes them into the middle of a function
      #
      # @param sql [String]
      # @param dialect [Symbol]
      # @return [Boolean]
      def self.left_in?(sql, dialect:)
        bytes = sql.b
        found = bytes.enum_for(:scan, MARKER).map { [Regexp.last_match.begin(0), Regexp.last_match[1]] }
        return false unless found.map(&:last).intersect?(EDGES)

        quoted = SqlLexer.new(sql, dialect:).quoted
        found.group_by { |position, _| quoted.bsearch { |range| range.end > position }&.then { |range| range if range.begin <= position } }.any? do |range, markers|
          signs = markers.map(&:last)
          range ? conflict?(signs) : signs.intersect?(EDGES)
        end
      end

      # Whether the three come in the order in which git writes them
      def self.conflict?(signs)
        signs = signs.drop_while { |sign| sign != '<<<<<<<' }
        signs.drop_while { |sign| sign != '=======' }.include?('>>>>>>>')
      end
      private_class_method :conflict?

      # @param ours [String, nil]
      # @param theirs [String, nil]
      # @return [String] Both texts, whole
      def self.around(ours, theirs)
        ['<<<<<<< ours', ours, '=======', theirs, '>>>>>>> theirs'].compact.join("\n")
      end

      # @param ours [String]
      # @param theirs [String]
      # @return [String] One conflict from the first line that differs to the last
      def self.around_difference(ours, theirs)
        ours, theirs = [ours, theirs].map { |text| text.lines.map { |line| "#{line.delete_suffix("\n")}\n" } }
        head = ours.zip(theirs).take_while { |one, other| one == other }.size
        tail = ours.drop(head).reverse.zip(theirs.drop(head).reverse).take_while { |one, other| one == other }.size
        changed = [ours, theirs].map { |lines| lines[head...(lines.size - tail)].join }

        "#{ours.first(head).join}<<<<<<< ours\n#{changed.first}=======\n#{changed.last}>>>>>>> theirs\n#{ours.last(tail).join}"
      end
    end
  end
end
