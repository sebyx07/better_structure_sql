# frozen_string_literal: true

module BetterStructureSql
  class SchemaMerge
    # Writes two versions the way git shows a conflict
    module Markers
      # Not "=======", which may underline something in the body of a function
      MARKER = /^(?:<<<<<<<|>>>>>>>)(?: |\r?$)/

      # @param text [String]
      # @return [Boolean] Whether somebody left the markers of a conflict in it
      def self.left_in?(text) = text.match?(MARKER)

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
