# frozen_string_literal: true

module BetterStructureSql
  # Orders objects by what they depend on, in time linear in objects and dependencies
  #
  # Nothing here recurses: a chain of views on views can be longer than the Ruby stack is deep.
  #
  # Objects that depend on each other have no valid order. {#cycles} names them; every
  # other method keeps them all and breaks only dependencies inside the cycle.
  class DependencyResolver
    def initialize
      @dependencies = {}
    end

    # Adds an object and its dependencies to the resolver
    #
    # @param name [String] Object name
    # @param depends_on [Array<String>] Names of objects this depends on; names that are never added are ignored
    # @return [void]
    def add_object(name, depends_on: [])
      @dependencies[name] = Array(depends_on)
    end

    # Dependencies first, otherwise in the order the objects were added
    #
    # @return [Array<String>] Object names in dependency order
    def resolve
      seen = Set.new
      @dependencies.each_key.with_object([]) do |root, sorted|
        # Depth first; each entry is a name and the dependencies still to visit before it
        path = seen.add?(root) ? [[root, known_dependencies(root)]] : []
        until path.empty?
          name, pending = path.last
          if pending.empty?
            sorted << name
            path.pop
          elsif seen.add?(dependency = pending.shift)
            path << [dependency, known_dependencies(dependency)]
          end
        end
      end
    end

    # The order the objects were added, except that one added before its dependencies
    # waits until right after the last of them ({#resolve} moves the dependencies instead)
    #
    # @return [Array<String>] Object names in dependency order; members of a cycle, and what needs them, come last
    def resolve_by_waiting
      dependents = dependents_by_name
      missing = @dependencies.to_h { |name, _| [name, known_dependencies(name).size] }
      waiting = Set.new

      sorted = @dependencies.each_key.with_object([]) do |root, placed|
        next waiting << root unless missing[root].zero?

        ready = [root]
        while (name = ready.pop)
          placed << name
          freed = dependents[name].select { |dependent| (missing[dependent] -= 1).zero? && waiting.delete?(dependent) }
          ready.concat(freed.reverse)
        end
      end
      sorted.concat(waiting.to_a)
    end

    # How deep each object sits: the length of the longest dependency path below it
    #
    # Sorting by level, then by anything, is a valid order too. It moves less than {#resolve}
    # when an object is added: only the level of the objects that depend on it can change.
    #
    # @return [Hash<String, Integer>] Name => level, in the order of {#resolve}
    def levels
      resolve.each_with_object({}) do |name, levels|
        # A dependency without a level yet comes later in the order: the edge that a cycle breaks
        levels[name] = (@dependencies.fetch(name).filter_map { |dependency| levels[dependency] }.max || -1) + 1
      end
    end

    # Groups of objects that depend on each other, directly or through others of the group
    #
    # These are the strongly connected components (Kosaraju's algorithm): taken in reverse
    # {#resolve} order, all dependents an object still reaches are part of its own cycle.
    #
    # @return [Array<Array<String>>] Sorted names of each cycle, sorted
    def cycles
      dependents = dependents_by_name
      seen = Set.new
      components = resolve.reverse.filter_map do |root|
        next unless seen.add?(root)

        # Grows while it is iterated: breadth first
        [root].tap { |found| found.each { |name| found.concat(dependents[name].select { |dependent| seen.add?(dependent) }) } }
      end
      components.select(&:many?).map(&:sort).sort
    end

    private

    def known_dependencies(name)
      dependencies = @dependencies.fetch(name)
      # Most objects need nothing: worth not running this on every one of them
      return [] if dependencies.empty?

      dependencies.uniq.select { |dependency| @dependencies.key?(dependency) }
    end

    # @return [Hash<String, Array<String>>] Name => objects that depend on it, in the order they were added
    def dependents_by_name
      dependents = @dependencies.transform_values { [] }
      @dependencies.each_key { |name| known_dependencies(name).each { |dependency| dependents[dependency] << name } }
      dependents
    end
  end
end
