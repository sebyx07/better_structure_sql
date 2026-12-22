# frozen_string_literal: true

module BetterStructureSql
  class SchemaDiff
    # One line of an object's diff; kind is :context, :removed or :added
    Line = Data.define(:line, :kind)

    # Shortest line difference (Myers' O(ND) algorithm) of two texts
    class LineDiff
      # Beyond this many changed lines the shortest script is not worth its O(D²) memory:
      # the differing middle is reported as replaced
      MAX_EDITS = 1_000

      # @param old_lines [Array<String>]
      # @param new_lines [Array<String>]
      # @yieldparam line [String]
      # @yieldreturn [Object] What to compare instead of the line itself
      def initialize(old_lines, new_lines, &)
        @old_lines = old_lines
        @new_lines = new_lines
        @old_keys = block_given? ? old_lines.map(&) : old_lines
        @new_keys = block_given? ? new_lines.map(&) : new_lines
      end

      # @return [Array<Line>] Every line of both texts, in order; context lines as in the new text
      def lines
        shortest = [@old_keys.size, @new_keys.size].min
        head = (0...shortest).find { |index| @old_keys[index] != @new_keys[index] } || shortest
        tail = (0...(shortest - head)).find { |index| @old_keys[-1 - index] != @new_keys[-1 - index] } || (shortest - head)

        [
          *tag(@new_lines.first(head), :context),
          *middle(head...(@old_keys.size - tail), head...(@new_keys.size - tail)),
          *tag(@new_lines.last(tail), :context)
        ]
      end

      private

      def tag(lines, kind)
        lines.map { |line| Line.new(line:, kind:) }
      end

      def middle(old_range, new_range)
        old_keys = @old_keys[old_range]
        new_keys = @new_keys[new_range]
        trace = search(old_keys, new_keys) if old_keys.any? && new_keys.any?
        return tag(@old_lines[old_range], :removed) + tag(@new_lines[new_range], :added) if trace.nil?

        backtrack(trace, @old_lines[old_range], @new_lines[new_range])
      end

      # Greedy forward search
      #
      # @return [Array<Array<Integer>>, nil] For each number of edits, how far into the old
      #   text every diagonal had come before it (indexed by diagonal, negative ones from
      #   the end of the array); nil when the texts are more than MAX_EDITS apart
      def search(old_keys, new_keys)
        limit = [old_keys.size + new_keys.size, MAX_EDITS].min
        reach = Array.new((2 * limit) + 3, 0)
        trace = []

        (0..limit).each do |edits|
          trace << reach.dup
          (-edits..edits).step(2) do |diagonal|
            x = insertion?(reach, diagonal, edits) ? reach[diagonal + 1] : reach[diagonal - 1] + 1
            x += 1 while x < old_keys.size && x - diagonal < new_keys.size && old_keys[x] == new_keys[x - diagonal]
            reach[diagonal] = x
            return trace if x >= old_keys.size && x - diagonal >= new_keys.size
          end
        end
        nil
      end

      def insertion?(reach, diagonal, edits)
        diagonal == -edits || (diagonal != edits && reach[diagonal - 1] < reach[diagonal + 1])
      end

      # Walks the trace from the end of both texts back to their start
      def backtrack(trace, old_lines, new_lines)
        x = old_lines.size
        y = new_lines.size
        result = []

        (trace.size - 1).downto(0) do |edits|
          insertion = insertion?(trace[edits], x - y, edits)
          previous_diagonal = x - y + (insertion ? 1 : -1)
          previous_x = trace[edits][previous_diagonal]
          previous_y = previous_x - previous_diagonal

          while x > previous_x && y > previous_y && x.positive? && y.positive?
            x -= 1
            y -= 1
            result << Line.new(line: new_lines[y], kind: :context)
          end
          break if edits.zero?

          result << (insertion ? Line.new(line: new_lines[previous_y], kind: :added) : Line.new(line: old_lines[previous_x], kind: :removed))
          x = previous_x
          y = previous_y
        end
        result.reverse
      end
    end
  end
end
