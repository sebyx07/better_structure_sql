# frozen_string_literal: true

module BetterStructureSql
  # Orders collations, text search objects, custom types, functions, tables, indexes, views
  # and materialized views so each one is created after the objects it depends on.
  #
  # A fixed "functions, then tables, then views" order cannot load a function
  # returning SETOF a table or view, nor a view built on a materialized view.
  # The adapter reports the dependencies (PostgreSQL records them in pg_depend);
  # an adapter that reports none keeps the fixed order.
  #
  # Column defaults, checks, exclusion constraints, and the indexes and statistics of a materialized view
  # are nodes of their own ("relation:t" needs "default:t.id", which needs a function). They count as part
  # of their table, view or domain, unless the function needs that itself: then they are {#detached?} and
  # have to be added later.
  class CreationOrder
    RELATION_PREFIX = 'relation:'
    FUNCTION_PREFIX = 'function:'
    TYPE_PREFIX = 'type:'
    COLLATION_PREFIX = 'collation:'
    TEXT_SEARCH_PREFIX = 'text_search_'
    INDEX_PREFIX = 'index:'
    STATISTICS_PREFIX = 'statistics:'
    DEFAULT_PREFIX = 'default:'
    CHECK_PREFIX = 'check:'
    DOMAIN_DEFAULT_PREFIX = 'domain_default:'
    VIEW_INDEX_PREFIX = 'view_index:'
    VIEW_STATISTICS_PREFIX = 'view_statistics:'

    # What a statement of its own can add to an object that exists
    PART_PREFIXES = [DEFAULT_PREFIX, CHECK_PREFIX, DOMAIN_DEFAULT_PREFIX, VIEW_INDEX_PREFIX, VIEW_STATISTICS_PREFIX].freeze
    private_constant :PART_PREFIXES

    # A statement to place
    #
    # key:       its dependency key
    # kind:      Section kind it is written under
    # statement: the {Statement}
    # needs:     dependency keys it needs besides the ones the adapter reports
    Entry = Data.define(:key, :kind, :statement, :needs)

    # Builds the creation order for a database
    #
    # @param adapter [Adapters::BaseAdapter] Adapter of the database being dumped
    # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database connection
    # @return [CreationOrder]
    def self.for(adapter, connection)
      new(adapter.fetch_dependencies(connection))
    end

    # @param name [String] View, materialized view or table name
    # @return [String] Dependency key
    def self.relation_key(name)
      "#{RELATION_PREFIX}#{name}"
    end

    # @param name [String] Enum, composite, range or domain name
    # @return [String] Dependency key
    def self.type_key(name)
      "#{TYPE_PREFIX}#{name}"
    end

    # @param function [Hash] Function hash with :name and :arguments
    # @return [String] Dependency key
    def self.function_key(function)
      "#{FUNCTION_PREFIX}#{function[:name]}(#{function[:arguments]})"
    end

    # @param name [String] Collation name
    # @return [String] Dependency key
    def self.collation_key(name)
      "#{COLLATION_PREFIX}#{name}"
    end

    # @param object [Hash] Text search object with :type ('dictionary' or 'configuration') and :name
    # @return [String] Dependency key
    def self.text_search_key(object)
      "#{TEXT_SEARCH_PREFIX}#{object[:type]}:#{object[:name]}"
    end

    # @param name [String] Name of a table index
    # @return [String] Dependency key
    def self.index_key(name)
      "#{INDEX_PREFIX}#{name}"
    end

    # @param name [String] Name of extended statistics on a table
    # @return [String] Dependency key
    def self.statistics_key(name)
      "#{STATISTICS_PREFIX}#{name}"
    end

    # @param relation [String] Table or view name
    # @param column [String] Column name
    # @return [String] Dependency key of the column's default
    def self.default_key(relation, column)
      "#{DEFAULT_PREFIX}#{relation}.#{column}"
    end

    # @param owner [String] Table or domain name
    # @param constraint [String] Name of a CHECK or EXCLUDE constraint
    # @return [String] Dependency key
    def self.check_key(owner, constraint)
      "#{CHECK_PREFIX}#{owner}.#{constraint}"
    end

    # @param name [String] Domain name
    # @return [String] Dependency key of its default
    def self.domain_default_key(name)
      "#{DOMAIN_DEFAULT_PREFIX}#{name}"
    end

    # @param name [String] Name of an index of a materialized view
    # @return [String] Dependency key
    def self.view_index_key(name)
      "#{VIEW_INDEX_PREFIX}#{name}"
    end

    # @param name [String] Name of extended statistics on a materialized view
    # @return [String] Dependency key
    def self.view_statistics_key(name)
      "#{VIEW_STATISTICS_PREFIX}#{name}"
    end

    # @param dependencies [Hash<String, Array<String>>] Dependency key => keys it depends on
    def initialize(dependencies)
      parts, objects = dependencies.partition { |key, _| key.start_with?(*PART_PREFIXES) }.map(&:to_h)
      @detached = parts.empty? ? Set.new : resolver(dependencies.keys, dependencies).cycles.flatten.to_set & parts.keys

      @dependencies = objects.to_h do |key, needs|
        [key, needs.flat_map { |need| @detached.include?(need) ? [] : parts.fetch(need, [need]) }]
      end
      objects.each do |key, needs|
        needs.each { |need| @dependencies[need] = [key, *parts.fetch(need)] if @detached.include?(need) }
      end
      check_domains_before_use
    end

    # Whether a part cannot come with its table, view or domain, because what it calls needs that
    #
    # @param key [String] Dependency key of the default, constraint, index or statistics
    # @return [Boolean]
    def detached?(key)
      @detached.include?(key)
    end

    # @return [Boolean] Whether any part is {#detached?}
    def detached_parts?
      @detached.any?
    end

    # Whether an object needs a relation (or sequence) to exist, directly or through other objects
    #
    # @param key [String] Dependency key
    # @return [Boolean]
    def needs_relation?(key)
      relation_dependents.include?(key)
    end

    # Whether an object needs a routine to exist, directly or through other objects
    #
    # @param key [String] Dependency key
    # @return [Boolean]
    def needs_function?(key)
      function_dependents.include?(key)
    end

    # Everything the given objects need, directly or through other objects
    #
    # @param keys [Array<String>] Dependency keys
    # @return [Set<String>] Dependency keys
    def needed_by(keys)
      reach(keys, @dependencies)
    end

    # Sorts entries so dependencies come first, otherwise keeping the given order
    #
    # @param entries [Array<Entry>] Statements to place
    # @return [Array<Entry>] Entries in creation order
    def sort(entries)
      with_levels(entries).map(&:first)
    end

    # The entries as {#sort} orders them, and how deep each one sits among them
    #
    # @param entries [Array<Entry>] Statements to place
    # @return [Array<Array(Entry, Integer)>] Entry and level (see {DependencyResolver#levels})
    def with_levels(entries)
      by_key = entries.group_by(&:key)
      entry_resolver(by_key).levels.flat_map { |key, level| by_key.fetch(key).map { |entry| [entry, level] } }
    end

    # Objects that need each other, so no order of their statements loads: functions with
    # BEGIN ATOMIC bodies that call each other, a view and a function on its row type
    #
    # @return [Array<Array<String>>] Dependency keys of each cycle
    def cycles
      @cycles ||= resolver(@dependencies.keys).cycles
    end

    # The {#cycles} among some statements, counting what these need besides the reported dependencies
    #
    # @param entries [Array<Entry>] Statements to place
    # @return [Array<Array<String>>] Dependency keys of each cycle
    def cycles_among(entries)
      # Without one among all objects there is none among some of them
      return [] if cycles.empty? && entries.all? { |entry| entry.needs.empty? }

      entry_resolver(entries.group_by(&:key)).cycles
    end

    private

    # PostgreSQL adds no check to a domain while a table has an array, a composite type or a range of it. So the types
    # and relations that use the domain wait for a detached check, except those that the check itself needs.
    # The dependencies do not tell how they use it.
    def check_domains_before_use
      checks = @detached.select { |key| key.start_with?(CHECK_PREFIX) }.sort
      checks.each do |check|
        domain = @dependencies.fetch(check).first
        next unless domain.start_with?(TYPE_PREFIX)

        needed = needed_by([check])
        @dependencies.each do |key, needs|
          next unless key.start_with?(TYPE_PREFIX, RELATION_PREFIX) && needs.include?(domain) && needed.exclude?(key)

          @dependencies[key] = [*needs, check]
        end
      end
    end

    # @param entries [Hash<String, Array<Entry>>] Entries by dependency key
    def entry_resolver(entries)
      resolver(entries.keys, entries.to_h { |key, same| [key, @dependencies.fetch(key, []) + same.flat_map(&:needs)] })
    end

    def resolver(keys, dependencies = @dependencies)
      DependencyResolver.new.tap do |resolver|
        keys.each { |key| resolver.add_object(key, depends_on: dependencies[key]) }
      end
    end

    def relation_dependents
      @relation_dependents ||= dependents_of(RELATION_PREFIX)
    end

    def function_dependents
      @function_dependents ||= dependents_of(FUNCTION_PREFIX)
    end

    # @param prefix [String] Key prefix of a kind of object
    # @return [Set<String>] Everything that needs an object of that kind
    def dependents_of(prefix)
      reach(dependents.keys.select { |key| key.start_with?(prefix) }, dependents)
    end

    # @return [Hash<String, Array<String>>] Dependency key => keys that depend on it
    def dependents
      @dependents ||= @dependencies.each_with_object({}) do |(key, needs), dependents|
        needs.each { |need| (dependents[need] ||= []) << key }
      end
    end

    # Breadth first search
    #
    # @param keys [Array<String>] Where to start
    # @param edges [Hash<String, Array<String>>] Key => next keys
    # @return [Set<String>] Keys at the end of at least one edge
    def reach(keys, edges)
      queue = keys.dup
      found = Set.new
      # Grows while it is iterated
      queue.each { |key| queue.concat(edges.fetch(key, []).select { |following| found.add?(following) }) }
      found
    end
  end
end
