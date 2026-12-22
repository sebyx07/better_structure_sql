# frozen_string_literal: true

require 'spec_helper'

RSpec.describe BetterStructureSql::DependencyResolver do
  def resolver_for(graph)
    described_class.new.tap do |resolver|
      graph.each { |name, depends_on| resolver.add_object(name, depends_on:) }
    end
  end

  # Dependencies that come after the object that needs them
  def violations(order, graph)
    position = order.each_with_index.to_h
    graph.flat_map do |name, needs|
      needs.select { |need| position.key?(need) && position[need] > position[name] }.map { |need| [name, need] }
    end
  end

  # Names in random order, so that name order says nothing about dependencies.
  # Without cycles an object only needs earlier ones, which are then shuffled.
  def random_graph(random, cycles: false)
    names = Array.new(random.rand(1..25)) { |index| "o#{index}" }.shuffle(random:)
    pairs = names.each_with_index.map do |name, index|
      candidates = cycles ? names - [name] : names.first(index)
      [name, [*candidates.sample(random.rand(0..(cycles ? 2 : 4)), random:), *('unknown' if random.rand < 0.5)]]
    end
    pairs.shuffle(random:).to_h
  end

  def reachable(graph, from)
    queue = [from]
    queue.each { |name| queue.concat(graph.fetch(name, []) - queue) }
    queue
  end

  describe '#resolve' do
    it 'puts dependencies first and otherwise keeps the order objects were added' do
      graph = { 'a_view' => %w[m_view z_table], 'b_view' => [], 'm_view' => ['z_table'], 'z_table' => [] }

      expect(resolver_for(graph).resolve).to eq(%w[z_table m_view a_view b_view])
    end

    it 'keeps an order that already works, whatever else would work too' do
      graph = { 'z' => [], 'm' => ['z'], 'b' => [], 'a' => %w[z b] }

      expect(resolver_for(graph).resolve).to eq(%w[z m b a])
    end

    it 'ignores dependencies on names that were never added, and an object that needs itself' do
      expect(resolver_for('a' => %w[missing a b], 'b' => []).resolve).to eq(%w[b a])
    end

    it 'keeps every object of a cycle and still puts what the cycle needs first' do
      graph = { 'user' => ['a'], 'a' => %w[b base], 'b' => ['a'], 'base' => [] }

      expect(resolver_for(graph).resolve).to eq(%w[b base a user])
    end
  end

  describe '#resolve_by_waiting' do
    it 'moves an object right after the last of its dependencies, followed by what waits for it' do
      graph = { 'a' => %w[y z], 'b' => ['y'], 'c' => ['b'], 'm' => [], 'y' => [], 'z' => [] }

      expect(resolver_for(graph).resolve_by_waiting).to eq(%w[m y b c z a])
    end

    it 'puts the members of a cycle last, in the order they were added' do
      expect(resolver_for('b' => ['a'], 'a' => ['b'], 'c' => []).resolve_by_waiting).to eq(%w[c b a])
    end
  end

  describe '#levels' do
    it 'is the length of the longest dependency path' do
      graph = { 'top' => %w[base middle], 'middle' => ['base'], 'base' => [], 'alone' => [] }

      expect(resolver_for(graph).levels).to eq('base' => 0, 'middle' => 1, 'top' => 2, 'alone' => 0)
    end

    it 'changes only for dependents when an object is added' do
      graph = { 'a' => ['b'], 'b' => [], 'c' => ['b'], 'd' => ['a'] }
      before = resolver_for(graph).levels
      after = resolver_for('0_new' => ['b'], **graph, 'a' => %w[b 0_new]).levels

      expect(before).to eq('b' => 0, 'a' => 1, 'c' => 1, 'd' => 2)
      expect(after).to eq('b' => 0, '0_new' => 1, 'a' => 2, 'c' => 1, 'd' => 3)
    end
  end

  describe '#cycles' do
    it 'names the objects that need each other, not those that only need a cycle' do
      graph = { 'user' => ['b'], 'b' => ['a'], 'a' => %w[b base], 'base' => [], 'z' => ['y'], 'y' => ['x'], 'x' => ['z'] }

      expect(resolver_for(graph).cycles).to eq([%w[a b], %w[x y z]])
    end

    it 'is empty without one' do
      expect(resolver_for('a' => %w[b c], 'b' => ['c'], 'c' => []).cycles).to eq([])
    end
  end

  describe 'on random graphs' do
    it 'returns valid orders, by dependency and by level then name' do
      200.times do |seed|
        graph = random_graph(Random.new(seed))
        resolver = resolver_for(graph)
        levels = resolver.levels
        by_level = graph.keys.sort_by { |name| [levels.fetch(name), name] }

        [resolver.resolve, resolver.resolve_by_waiting, by_level].each do |order|
          expect(order).to match_array(graph.keys), "seed #{seed}"
          expect(violations(order, graph)).to be_empty, "seed #{seed}"
        end
        expect(resolver.cycles).to be_empty, "seed #{seed}"
      end
    end

    it 'finds exactly the cycles and breaks nothing but dependencies inside one' do
      200.times do |seed|
        graph = random_graph(Random.new(seed), cycles: true)
        resolver = resolver_for(graph)
        levels = resolver.levels
        mutual = graph.keys.map { |name| graph.keys.select { |other| reachable(graph, name).include?(other) && reachable(graph, other).include?(name) }.sort }
        cycles = mutual.uniq.select(&:many?).sort

        expect(resolver.cycles).to eq(cycles), "seed #{seed}"
        [resolver.resolve, graph.keys.sort_by { |name| [levels.fetch(name), name] }].each do |order|
          expect(order).to match_array(graph.keys), "seed #{seed}"
          expect(violations(order, graph)).to all(satisfy { |pair| cycles.any? { |cycle| (pair - cycle).empty? } }), "seed #{seed}"
        end
      end
    end
  end

  # One view on another, 20,000 deep, added in the worst order: recursion overflows
  # the stack at about 3,300 and anything quadratic takes minutes.
  it 'handles a chain of 20,000 objects' do
    count = 20_000
    resolver = resolver_for((1..count).to_h { |index| ["v#{index}", ["v#{index + 1}"]] })

    started = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    expect(resolver.resolve.values_at(0, -1)).to eq(%W[v#{count} v1])
    expect(resolver.resolve_by_waiting.values_at(0, -1)).to eq(%W[v#{count} v1])
    expect(resolver.levels['v1']).to eq(count - 1)
    expect(resolver.cycles).to eq([])
    expect(Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - started).to be < 10
  end
end
