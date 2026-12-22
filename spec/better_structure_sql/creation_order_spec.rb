# frozen_string_literal: true

require 'spec_helper'

RSpec.describe BetterStructureSql::CreationOrder do
  subject(:order) { described_class.new(dependencies) }

  let(:dependencies) do
    {
      'relation:a_view' => ['relation:z_matview', 'function:rows()'],
      'function:rows()' => ['relation:orders'],
      'function:wrapper()' => ['function:rows()'],
      'function:loop_a()' => ['function:loop_b()'],
      'function:loop_b()' => ['function:loop_a()'],
      'type:even_int' => ['function:is_even(i integer)'],
      'type:pair' => ['type:even_int'],
      'type:kind' => []
    }
  end

  def entry(key, needs: [], sql: key)
    statement = BetterStructureSql::Statement.new(name: key, sql:)
    described_class::Entry.new(key:, kind: :views, statement:, needs:)
  end

  def sorted(*keys)
    order.sort(keys.map { |key| entry(key) }).map(&:key)
  end

  describe '#needs_relation?' do
    it 'is true for a routine with a relation in its signature or body' do
      expect(order.needs_relation?('function:rows()')).to be true
    end

    it 'is true for a routine that calls such a routine' do
      expect(order.needs_relation?('function:wrapper()')).to be true
    end

    it 'is false for routines without dependencies or with circular routine dependencies' do
      expect(order.needs_relation?('function:plain()')).to be false
      expect(order.needs_relation?('function:loop_a()')).to be false
    end

    it 'is false for a relation nothing says about' do
      expect(order.needs_relation?('relation:orders')).to be false
    end
  end

  describe '#needs_function?' do
    it 'is true for a type whose domain CHECK calls a routine, directly or through another type' do
      expect(order.needs_function?('type:even_int')).to be true
      expect(order.needs_function?('type:pair')).to be true
    end

    it 'is false for types that only use other types' do
      expect(order.needs_function?('type:kind')).to be false
    end
  end

  describe '#needed_by' do
    it 'follows dependencies to the end, also around a cycle' do
      expect(order.needed_by(['function:wrapper()'])).to eq(Set['function:rows()', 'relation:orders'])
      expect(order.needed_by(['function:loop_a()'])).to eq(Set['function:loop_a()', 'function:loop_b()'])
      expect(order.needed_by(['function:plain()'])).to be_empty
    end
  end

  describe '#sort' do
    it 'puts dependencies first and otherwise keeps the given order' do
      expect(sorted('relation:a_view', 'relation:b_view', 'relation:z_matview', 'function:rows()'))
        .to eq(%w[relation:z_matview function:rows() relation:a_view relation:b_view])
    end

    it 'ignores dependencies that are not being sorted' do
      expect(sorted('function:rows()', 'relation:a_view')).to eq(%w[function:rows() relation:a_view])
    end

    it 'keeps every object of a dependency cycle' do
      expect(sorted('function:loop_a()', 'function:loop_b()')).to eq(%w[function:loop_b() function:loop_a()])
    end

    it 'keeps objects with colliding keys (a MySQL function and procedure may share a name)' do
      entries = [entry('function:f()', sql: 'FUNCTION'), entry('function:f()', sql: 'PROCEDURE')]

      expect(order.sort(entries)).to eq(entries)
    end

    it 'respects what an entry needs besides the reported dependencies' do
      entries = [entry('table_settings:users', needs: ['index:users_name']), entry('index:users_name')]

      expect(order.sort(entries).map(&:key)).to eq(%w[index:users_name table_settings:users])
    end
  end

  describe '#with_levels' do
    def levels(*entries)
      order.with_levels(entries).map { |entry, level| [entry.key, level] }
    end

    it 'counts only the given entries, in creation order' do
      expect(levels(entry('relation:a_view'), entry('function:wrapper()'), entry('function:rows()')))
        .to eq([['function:rows()', 0], ['relation:a_view', 1], ['function:wrapper()', 1]])
    end

    it 'counts what an entry needs besides the reported dependencies' do
      expect(levels(entry('table_settings:users', needs: ['index:users_name']), entry('index:users_name')))
        .to eq([['index:users_name', 0], ['table_settings:users', 1]])
    end
  end

  describe '#cycles' do
    it 'names objects that need each other' do
      expect(order.cycles).to eq([%w[function:loop_a() function:loop_b()]])
    end
  end

  describe '#cycles_among' do
    it 'looks at the given entries only' do
      expect(order.cycles_among([entry('function:loop_a()'), entry('function:loop_b()')])).to eq([%w[function:loop_a() function:loop_b()]])
      expect(order.cycles_among([entry('function:loop_a()'), entry('function:rows()')])).to eq([])
    end

    it 'counts what entries need besides the reported dependencies' do
      order = described_class.new('function:next()' => ['relation:child'], 'relation:child' => [])
      entries = [entry('relation:child', needs: ['default:parent.id']), entry('default:parent.id', needs: ['function:next()']), entry('function:next()')]

      expect(order.cycles).to eq([])
      expect(order.cycles_among(entries)).to eq([%w[default:parent.id function:next() relation:child]])
    end
  end

  it 'knows when no default or check is detached' do
    expect(order.detached_parts?).to be false
  end

  describe 'column defaults and checks' do
    let(:dependencies) do
      {
        'check:orders.valid' => ['function:valid(orders)'],
        'default:orders.number' => ['function:next_number()'],
        'default:orders.rate' => ['function:rate()'],
        'function:next_number()' => ['relation:orders'],
        'function:rate()' => ['relation:settings'],
        'function:valid(orders)' => ['relation:orders'],
        'relation:orders' => ['check:orders.valid', 'default:orders.number', 'default:orders.rate']
      }
    end

    it 'belong to their table, unless what they call needs that table' do
      expect(order.detached?('default:orders.rate')).to be false
      expect(order.detached?('default:orders.number')).to be true
      expect(order.detached?('check:orders.valid')).to be true
      expect(order.detached_parts?).to be true
      expect(order.needed_by(['relation:orders'])).to eq(Set['function:rate()', 'relation:settings'])
    end

    it 'follow both the table and the function when detached' do
      expect(sorted('relation:orders', 'default:orders.number', 'relation:settings', 'function:next_number()', 'function:rate()'))
        .to eq(%w[relation:settings function:rate() relation:orders function:next_number() default:orders.number])
      expect(order.cycles).to eq([])
    end
  end

  describe '.for' do
    it 'does not query databases without dependency catalogs' do
      adapter = BetterStructureSql::Adapters::BaseAdapter.allocate
      entries = [entry('relation:b'), entry('relation:a')]

      expect(described_class.for(adapter, double('connection')).sort(entries)).to eq(entries)
    end
  end

  it 'builds keys that match the dependency catalog format' do
    expect(described_class.relation_key('orders')).to eq('relation:orders')
    expect(described_class.type_key('mood')).to eq('type:mood')
    expect(described_class.function_key(name: 'add', arguments: 'a integer, b integer')).to eq('function:add(a integer, b integer)')
    expect(described_class.collation_key('german')).to eq('collation:german')
    expect(described_class.text_search_key(type: 'dictionary', name: 'plain')).to eq('text_search_dictionary:plain')
    expect(described_class.index_key('orders_number')).to eq('index:orders_number')
    expect(described_class.default_key('orders', 'number')).to eq('default:orders.number')
    expect(described_class.check_key('orders', 'valid')).to eq('check:orders.valid')
  end

  # Every key asked, on a graph where each reaches everything below it
  it 'answers for 20,000 objects with one search' do
    count = 20_000
    order = described_class.new((1..count).to_h { |index| ["function:f#{index}()", ["function:f#{index + 1}()", "function:f#{index + 2}()"]] })

    started = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    expect((1..count).count { |index| order.needs_relation?("function:f#{index}()") }).to eq(0)
    expect((1..count).count { |index| order.needs_function?("function:f#{index}()") }).to eq(count)
    expect(Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - started).to be < 10
  end
end
