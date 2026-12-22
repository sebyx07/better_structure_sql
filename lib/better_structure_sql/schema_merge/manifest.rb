# frozen_string_literal: true

require 'json'
require_relative 'markers'

module BetterStructureSql
  class SchemaMerge
    # Merges _manifest.json: line counts add up, everything else is taken from the side that changed it
    class Manifest
      # @return [Array<String>] What both sides changed in different ways
      attr_reader :conflicts

      # @param base [String] Manifest both sides started from, empty when they both added it
      # @param ours [String] Manifest of the current branch
      # @param theirs [String] Manifest of the branch being merged
      def initialize(base, ours, theirs)
        @conflicts = []
        @ours = ours
        @theirs = theirs
        @merged = merge_hash(*[base, ours, theirs].map { |json| json.strip.empty? ? {} : JSON.parse(json) })
      end

      # @return [String] Merged manifest; what is in conflict stands between git's conflict markers
      def to_s
        return Markers.around_difference(@ours, @theirs) if conflicts.any?

        "#{JSON.pretty_generate(with_totals(@merged))}#{@ours[/\s*\z/]}"
      end

      private

      def merge_hash(base, ours, theirs)
        keys = ours.keys | theirs.keys
        keys.sort! if keys.all?(/\A\d+_/)
        keys.filter_map { |key| merge(key, base[key], ours[key], theirs[key]).then { |value| [key, value] unless value.nil? } }.to_h
      end

      def merge(key, base, ours, theirs)
        return merge_hash(base || {}, ours, theirs) if ours.is_a?(Hash) && theirs.is_a?(Hash)
        return ours if theirs == base
        return theirs if ours == base
        # The same number twice may be the same file twice, or two of them
        return ours + theirs - base.to_i if key.end_with?('lines') && ours && theirs
        # Counted again at the end
        return ours || theirs if key == 'total_files' || (ours == theirs && key != 'files')

        @conflicts << key
      end

      def with_totals(manifest)
        totals = %w[files lines].to_h { |count| ["total_#{count}", manifest.fetch('directories', {}).values.sum { |directory| directory[count] }] }
        manifest.merge(totals.slice(*manifest.keys))
      end
    end
  end
end
