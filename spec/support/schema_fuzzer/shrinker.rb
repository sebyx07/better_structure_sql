# frozen_string_literal: true

module SchemaFuzzer
  # Delta debugging: removes everything a failure does not need
  module Shrinker
    module_function

    # Drops statements, then parts of the remaining ones, until nothing can go without the block losing sight of the failure
    #
    # @param statements [Array<Statement>]
    # @yieldparam candidate [Array<Statement>]
    # @yieldreturn [Boolean] Whether the candidate still fails the same way
    # @return [Array<Statement>]
    def shrink(statements, &)
      loop do
        before = statements
        statements = without_parts(minimize(statements, &), &)
        return statements if statements == before
      end
    end

    def without_parts(statements)
      statements.each_index do |index|
        with_parts = lambda do |parts|
          statements.dup.tap { |copy| copy[index] = copy[index].with(parts:) }
        end
        parts = minimize(statements[index].parts) { |candidate| yield with_parts.call(candidate) }
        statements = with_parts.call(parts)
      end
      statements
    end

    # Removes ever smaller runs of elements, single elements until none can go
    def minimize(list)
      size = [list.size / 2, 1].max
      loop do
        before = list.size
        index = 0
        while index < list.size
          candidate = list[0...index] + list[(index + size)..].to_a
          yield(candidate) ? list = candidate : index += size
        end
        break if size == 1 && list.size == before

        size = [size / 2, 1].max
      end
      list
    end
  end
end
