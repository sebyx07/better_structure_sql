# frozen_string_literal: true

require 'spec_helper'
require 'timeout'

RSpec.describe BetterStructureSql::DetachedParts do
  # Tables whose defaults of the given columns, or whose checks, call a function that needs them
  def detach(tables, *keys)
    described_class.new(tables, instance_double(BetterStructureSql::CreationOrder).tap do |order|
      allow(order).to receive(:detached?) { |key| keys.include?(key) }
    end)
  end

  def table(name, default = nil, **)
    { name:, columns: [{ name: 'v', default: }], constraints: [], ** }
  end

  # An inheritance child that does not list the column. Without a setting it has the default of its parent
  def child(name, inherits, *default)
    { name:, columns: [], constraints: [], inherits:, column_settings: default.map { |value| { column: 'v', default: value, storage: 'MAIN' } } }
  end

  def check(name) = { name:, type: :check, definition: "CHECK (#{name}())" }

  def defaults(parts) = parts.map { |part| [part[:table], part[:default]] }

  it 'takes out the detached defaults and checks and leaves the others' do
    constraints = [check('valid'), check('positive'), { name: 'valid_key', type: :unique, definition: 'UNIQUE (v)' }]
    parts = detach([{ **table('orders', 'next_number()'), constraints: }, table('payments', '1')], 'default:orders.v', 'check:orders.valid')

    orders, payments = parts.remaining_tables
    expect(orders[:columns]).to eq([{ name: 'v', default: nil }])
    expect(orders[:constraints].pluck(:name)).to eq(%w[positive valid_key])
    expect(payments[:columns]).to eq([{ name: 'v', default: '1' }])
    expect(parts.parts).to eq(
      [
        { key: 'default:orders.v', needs: ['relation:orders'], owner: 'orders', table: 'orders', column: 'v', default: 'next_number()' },
        { key: 'check:orders.valid', needs: [], owner: 'orders', table: 'orders', constraint: 'valid', definition: 'CHECK (valid())' }
      ]
    )
  end

  it 'splits the detached defaults of views off and leaves the others' do
    settings = %w[id note].map { |column| { column:, default: "#{column}()" } }
    views = [{ schema: 'public', name: 'a', definition: 'SELECT 1', column_defaults: settings }, { schema: 'public', name: 'b', definition: 'SELECT 2' }]
    order = BetterStructureSql::CreationOrder.new(
      'default:a.id' => ['function:id()'], 'default:a.note' => ['function:note()'], 'function:id()' => ['relation:a'],
      'relation:a' => %w[default:a.id default:a.note]
    )

    expect(described_class.split_views(views, order)).to eq(
      [
        [{ schema: 'public', name: 'a', definition: 'SELECT 1', column_defaults: settings.last(1) }, views.last],
        [{ schema: 'public', name: 'a', exists: true, column_defaults: settings.first(1) }]
      ]
    )
  end

  it 'looks at each of 5,000 tables with a detached default of its own only once' do
    names = (1..5_000).map { |index| "t#{index}" }
    order = BetterStructureSql::CreationOrder.new(
      names.flat_map { |name| [["relation:#{name}", ["default:#{name}.#{name}"]], ["default:#{name}.#{name}", ["relation:#{name}"]]] }.to_h
    )
    tables = names.map { |name| { name:, columns: [{ name:, default: "'#{name}'::regclass" }], constraints: [] } }

    started = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    expect(described_class.new(tables, order).parts.pluck(:table)).to eq(names)
    expect(Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - started).to be < 5
  end

  it 'looks up the default of each parent only once, however many ways lead there' do
    layers = (1..40).map do |layer|
      parents = layer == 1 ? ['t'] : %W[t#{layer - 1}_1 t#{layer - 1}_2]
      [child("t#{layer}_1", parents), child("t#{layer}_2", parents)]
    end
    parts = nil

    expect { Timeout.timeout(5) { parts = detach([table('t', 'next_number()'), *layers.flatten(1)], 'default:t.v').parts } }.not_to raise_error
    expect(parts.pluck(:table)).to eq(['t'])
  end

  describe 'partitions, whose dependencies are reported for the root of their tree' do
    it 'take the default of a partition out of the partition' do
      parts = detach([table('orders', partitions: [table('orders_1', 'highest()'), table('orders_2')])], 'default:orders.v')

      expect(parts.remaining_tables.sole[:partitions].pluck(:columns)).to eq([[{ name: 'v', default: nil }]] * 2)
      expect(parts.parts)
        .to eq([{ key: 'default:orders.v', needs: ['relation:orders'], owner: 'orders', table: 'orders_1', column: 'v', default: 'highest()' }])
    end

    it 'give partitions with another default theirs back, at any depth' do
      own = table('own', '7', partitions: [table('nested', 'highest()'), table('nested_own', '7')])
      parts = detach([table('orders', 'highest()', partitions: [own, table('none'), table('same', 'highest()')])], 'default:orders.v').parts

      expect(defaults(parts)).to eq([['orders', 'highest()'], %w[own 7], ['nested', 'highest()'], ['none', nil]])
    end

    it 'add the check of a partition before that of its parent, which would bring it' do
      partition = { **table('orders_1'), constraints: [check('valid')] }
      parts = detach([{ **table('orders', partitions: [partition]), constraints: [check('valid')] }], 'check:orders.valid')

      expect(parts.parts.pluck(:table)).to eq(%w[orders_1 orders])
      expect(parts.remaining_tables.sole[:partitions].sole[:constraints]).to eq([])
    end
  end

  describe 'inheritance children' do
    it 'get their own default back after that of their parent, which waits for all of them' do
      tables = [table('parent', 'highest()'), child('same', ['parent']), child('own', ['parent'], '7'), child('none', ['parent'], nil), child('grandchild', ['own'])]
      parts = detach(tables, 'default:parent.v').parts

      expect(defaults(parts)).to eq([['parent', 'highest()'], %w[own 7], ['none', nil]])
      expect(parts.pluck(:needs)).to eq(
        [
          %w[relation:parent relation:same relation:own relation:none relation:grandchild],
          %w[relation:own relation:grandchild default:parent.v],
          %w[relation:none default:parent.v]
        ]
      )
    end

    it 'lose only the detached default from their settings' do
      parts = detach([table('parent', '1'), child('own', ['parent'], 'highest()')], 'default:own.v')

      expect(parts.remaining_tables.last[:column_settings]).to eq([{ column: 'v', storage: 'MAIN' }])
      expect(defaults(parts.parts)).to eq([['own', 'highest()']])
    end

    it 'do not give a parent its detached default back, which their creation has changed' do
      settings = [{ name: 'a', column: 'v', setting: :default }, { name: 'b', column: 'v', setting: :default }, { name: 'a', column: 'v', setting: :storage }]
      both = child('both', %w[a b]).merge(parent_settings: settings)
      parts = detach([table('a', 'highest()'), table('b', '2'), both], 'default:a.v')

      expect(parts.remaining_tables.last[:parent_settings]).to eq(settings.drop(1))
    end

    it 'with two parents keep their default whichever parent is changed last' do
      tables = [table('a', 'f()'), table('b', 'g()'), child('both', %w[a b]), child('second', %w[a b], 'g()')]
      parts = detach(tables, 'default:a.v', 'default:b.v').parts

      expect(defaults(parts)).to eq([['a', 'f()'], ['b', 'g()'], ['both', 'f()'], ['second', 'g()']])
      expect(parts.last[:needs]).to eq(%w[relation:second default:a.v default:b.v])
    end
  end
end
