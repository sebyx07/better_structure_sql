# frozen_string_literal: true

require 'json'
require_relative 'markers'

module BetterStructureSql
  class SchemaMerge
    # Merges _manifest.json, which names the settings of a dump
    class Manifest
      # Dumps before 1.0 wrote them. Nothing reads them, both branches change them, and the next dump leaves them out
      COUNTS = %w[total_files total_lines max_lines_per_file directories].freeze

      # @return [Array<String>] Why it is a conflict
      attr_reader :conflicts

      # @param base [String] Manifest both sides started from, empty when they both added it
      # @param ours [String] Manifest of the current branch
      # @param theirs [String] Manifest of the branch being merged
      def initialize(base, ours, theirs)
        @conflicts = []
        @ours = ours
        @theirs = theirs
        manifests = [base, ours, theirs].map { |json| json.strip.empty? ? {} : JSON.parse(json) }
        if manifests.all?(Hash)
          @merged = merge(*manifests.map { |manifest| manifest.except(*COUNTS) })
        else
          @conflicts << 'it is not the manifest of a dump'
        end
      rescue JSON::ParserError
        @conflicts << 'it is not valid JSON'
      end

      # @return [String] Merged manifest; what is in conflict stands between git's conflict markers
      def to_s
        return Markers.around_difference(@ours, @theirs) if conflicts.any?

        "#{JSON.pretty_generate(@merged)}#{@ours[/\s*\z/]}"
      end

      private

      def merge(base, ours, theirs)
        return ours if ours == theirs || theirs == base
        return theirs if ours == base

        @conflicts << 'both sides changed the settings of the dump'
      end
    end
  end
end
