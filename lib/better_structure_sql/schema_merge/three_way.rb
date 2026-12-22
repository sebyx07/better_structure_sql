# frozen_string_literal: true

module BetterStructureSql
  class SchemaMerge
    # The order of a three-way merge of lists. An item has a key, a sortable #position among the items added at
    # the same place, and #part? when it belongs to the item before it
    class ThreeWay
      # @return [Hash] Items by key
      attr_reader :base, :ours, :theirs

      # @param lists [Array<Array<#key, #position, #part?>>] Items of the base, ours and theirs
      def initialize(*lists)
        @base, @ours, @theirs = lists.map { |items| items.index_by(&:key) }
      end

      # @return [Array] The item in the base, ours and theirs, nil where it is missing
      def versions(key) = [base[key], ours[key], theirs[key]]

      # The keys of all three lists. What one side removed keeps its place: the other side may have
      # added something after it
      #
      # @return [Array, nil] nil when both sides brought the items of the base into another order
      def order
        main = reordered?(theirs) ? theirs : ours
        return if main.equal?(theirs) && reordered?(ours)

        places = places(main)
        mine, other = [[ours, theirs], [theirs, ours]].map do |side, others|
          news = news(side).transform_values { |items| items.reject { |item| others.key?(item.key) } }
          reordered?(others) ? settled(news, places, others) : news
        end
        places.flat_map { |key| [key, *weave(Array(mine[key]), Array(other[key]))] }.compact
      end

      # @param side [Hash] {#ours} or {#theirs}
      # @return [Boolean] Whether what it kept of the base stands in another order there
      def reordered?(side)
        (base.keys & side.keys) != (side.keys & base.keys)
      end

      # @param side [Hash] {#ours} or {#theirs}
      # @return [Hash] New items of a side, by the key of the item before them that is in the base or on both sides.
      #   That may be one the side removed: a new item stands after those of a lower position
      def news(side)
        other = side.equal?(ours) ? theirs : ours
        losses = losses(side)
        after = nil
        lost = Array(losses[nil])
        side.each_with_object({}) do |(key, item), news|
          if base.key?(key)
            after = key
            lost = Array(losses[key])
          else
            after = lost.shift while lost.any? && compare(base[lost.first], item).negative?
            (news[after] ||= []) << item
            after = key if other.key?(key)
          end
        end
      end

      # @param side [Hash] {#ours} or {#theirs}
      # @return [Hash] Keys a side removed, by the key of the last item before them that it kept
      def losses(side)
        after = nil
        base.each_key.with_object({}) do |key, losses|
          side.key?(key) ? after = key : (losses[after] ||= []) << key
        end
      end

      private

      # The keys new items can stand after: those of the base, and new ones that both sides have
      def places(main)
        lost = losses(main)
        common = main.values.select { |item| base.key?(item.key) || (ours.key?(item.key) && theirs.key?(item.key)) }
        new = common.take_while { |item| !base.key?(item.key) }
        kept = common.drop(new.size).slice_before { |item| base.key?(item.key) }
        [[nil, new], *kept.map { |item, *added| [item.key, added] }].flat_map { |key, added| [key, *weave(Array(lost[key]).map { |lost_key| base[lost_key] }, added)] }
      end

      # The item before a new one may stand somewhere else on the other side. The new one still goes behind
      # everything of an earlier section
      def settled(news, places, main)
        numbers = places.each_with_index.to_h
        news.each_with_object({}) do |(place, items), settled|
          groups(items).each do |group|
            last = numbers[place]
            last += 1 while last + 1 < places.size && passes?(group.first, main[places[last + 1]] || base[places[last + 1]])
            (settled[places[last]] ||= []).concat(group)
          end
        end
      end

      # Whether a new item goes behind the one that follows its place
      def passes?(new, following)
        !new.part? && (following.part? || following.position.first < new.position.first)
      end

      # Merges two runs added at the same place into the order one dump would give them
      def weave(*runs)
        mine, other = runs.map { |run| groups(run) }
        woven = []
        woven.concat(compare(mine.first.first, other.first.first).positive? ? other.shift : mine.shift) while mine.any? && other.any?
        woven.concat(mine.flatten(1), other.flatten(1)).map(&:key)
      end

      # The parts of what stands before the run, one by one, then every other item with its parts
      def groups(run)
        parts = run.take_while(&:part?)
        parts.zip + run.drop(parts.size).slice_before { |item| !item.part? }.to_a
      end

      # Parts come first: they belong to what stands before all of the others
      def compare(item, other)
        [item, other].map { |one| [one.part? ? 0 : 1, *one.position] }.reduce(:<=>).to_i
      end
    end
  end
end
