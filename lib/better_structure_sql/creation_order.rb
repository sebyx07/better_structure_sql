# frozen_string_literal: true

module BetterStructureSql
  # Orders custom types, functions, views and materialized views so each one is
  # created after the objects it depends on.
  #
  # A fixed "functions, then tables, then views" order cannot load a function
  # returning SETOF a table or view, nor a view built on a materialized view.
  # The adapter reports the dependencies (PostgreSQL records them in pg_depend);
  # an adapter that reports none keeps the fixed order.
  class CreationOrder
    RELATION_PREFIX = 'relation:'
    FUNCTION_PREFIX = 'function:'
    TYPE_PREFIX = 'type:'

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

    # @param dependencies [Hash<String, Array<String>>] Dependency key => keys it depends on
    def initialize(dependencies)
      @dependencies = dependencies
    end

    # Whether an object needs a relation (or sequence) to exist, directly or through other objects
    #
    # @param key [String] Dependency key
    # @return [Boolean]
    def needs_relation?(key)
      needs?(key, RELATION_PREFIX)
    end

    # Whether an object needs a routine to exist, directly or through other objects
    #
    # @param key [String] Dependency key
    # @return [Boolean]
    def needs_function?(key)
      needs?(key, FUNCTION_PREFIX)
    end

    # Sorts objects so dependencies come first, otherwise keeping the given order
    #
    # @param keyed_objects [Array<Array(String, Object)>] Pairs of dependency key and object
    # @return [Array<Object>] Objects in creation order
    def sort(keyed_objects)
      return keyed_objects.map(&:last) if @dependencies.empty?

      resolver = DependencyResolver.new
      objects = keyed_objects.to_h
      objects.each_key { |key| resolver.add_object(key, :object, depends_on: @dependencies.fetch(key, [])) }

      resolver.resolve.map { |key| objects.fetch(key) }
    end

    private

    def needs?(key, prefix, seen = Set.new)
      return false unless seen.add?(key)

      @dependencies.fetch(key, []).any? { |dependency| dependency.start_with?(prefix) || needs?(dependency, prefix, seen) }
    end
  end
end
