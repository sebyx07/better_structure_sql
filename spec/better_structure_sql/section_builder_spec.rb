# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/simulated_database'

RSpec.describe BetterStructureSql::SectionBuilder do
  # An adapter that returns the lists it is given, by name of the fetch_ method without the prefix
  let(:adapter_class) do
    Class.new(BetterStructureSql::Adapters::BaseAdapter) do
      def initialize(lists)
        super(nil)
        lists.each { |list, objects| define_singleton_method(:"fetch_#{list}") { |_connection| objects } }
      end

      def dialect = :postgresql

      def supports_comments? = false

      def tables_preamble = "SET default_tablespace = '';"

      %i[extensions custom_types functions sequences tables indexes foreign_keys views materialized_views triggers].each do |list|
        define_method(:"fetch_#{list}") { |_connection| [] }
      end
    end
  end
  let(:config)     { BetterStructureSql::Configuration.new }
  let(:connection) { double('connection', table_exists?: false) }
  let(:logger)     { double('logger', warn: nil) }

  before { stub_const('Rails', double(logger:)) }

  def build(lists)
    described_class.new(config, connection, adapter_class.new(lists)).build
  end

  # [kind, directory, names] of each section
  def outline(sections)
    sections.map { |section| [section.kind, section.directory, section.statements.map(&:name)] }
  end

  def levels(sections, directory)
    sections.select { |section| section.directory == directory }.flat_map(&:statements).map { |statement| [statement.name, statement.level] }
  end

  def table(name, columns: [], constraints: [], **)
    { name:, columns: [{ name: 'id', type: 'integer', nullable: true }, *columns], constraints:, ** }
  end

  def function(name, arguments: '')
    { name:, arguments:, definition: "CREATE FUNCTION #{name}(#{arguments})" }
  end

  def extension(name, **) = { name:, quoted_name: name, ** }

  def view(name)
    { name:, definition: 'SELECT 1' }
  end

  def type(name, kind = 'enum')
    { name:, type: kind, values: ['a'], base_type: 'integer', constraints: [], attributes: [] }
  end

  it 'keeps the order and level of a list the adapter orders itself' do
    sections = build(extensions: [extension('postgis'), extension('pgrouting', level: 1), extension('citext')])

    expect(levels(sections, :extensions)).to eq([['postgis', 0], ['pgrouting', 1], ['citext', 0]])
  end

  describe 'the order of a schema without dependencies' do
    it 'is fixed' do
      sections = build(
        extensions: [extension('citext')], collations: [{ name: 'german', provider: 'icu', locale: 'de', deterministic: true }],
        custom_types: [type('amount', 'domain'), type('kind')], functions: [function('f')],
        sequences: [{ name: 's' }], tables: [table('b'), table('a')], indexes: [{ name: 'i', table: 'a', definition: 'CREATE INDEX i ON a (id)' }],
        views: [view('v')], materialized_views: [view('m')]
      )

      expect(outline(sections)).to eq(
        [
          [:extensions, :extensions, ['citext']], [:collations, :types, ['german']], [:types, :types, ['kind']], [:domains, :types, ['amount']],
          [:functions, :functions, ['f']], [:sequences, :sequences, ['s']], [:tables, :tables, %w[a b]], [:indexes, :indexes, ['a']],
          [:views, :views, ['v']], [:materialized_views, :views, ['m']]
        ]
      )
      expect(sections.flat_map(&:statements).map(&:level).uniq).to eq([0])
      expect(sections.filter_map(&:preamble)).to eq(["SET default_tablespace = '';"])
    end
  end

  describe 'tables' do
    # MariaDB lists them by the collation of its catalog
    it 'are sorted by name, whatever order the adapter returns and sort_tables says' do
      config.sort_tables = false

      sections = build(tables: %w[ArticleTags article_tags usersb users_a user_z].map { |name| table(name) })

      expect(outline(sections)).to eq([[:tables, :tables, %w[ArticleTags article_tags user_z users_a usersb]]])
    end

    it 'moves an inheritance child right after the last of its parents, one level up' do
      tables = [table('a', inherits: %w[y z]), table('b', inherits: ['y']), table('c', inherits: ['b']), table('m'), table('y'), table('z')]
      dependencies = { 'relation:a' => %w[relation:y relation:z], 'relation:b' => ['relation:y'], 'relation:c' => ['relation:b'] }

      expect(levels(build(tables:, dependencies:), :tables)).to eq([['m', 0], ['y', 0], ['b', 1], ['c', 2], ['z', 0], ['a', 1]])
    end

    it 'moves a table before one that uses its row type' do
      sections = build(tables: [table('a'), table('b'), table('z')], dependencies: { 'relation:a' => ['relation:z'] })

      expect(levels(sections, :tables)).to eq([['z', 0], ['a', 1], ['b', 0]])
    end

    it 'creates what a table needs, and that needs another table or a view, between the tables' do
      sections = build(
        tables: [table('a'), table('b'), table('z')], functions: [function('setting'), function('unrelated')], views: [view('current'), view('other')],
        dependencies: {
          'default:a.id' => ['function:setting()'], 'relation:a' => ['default:a.id'], 'function:setting()' => ['relation:current'],
          'relation:current' => ['relation:z'], 'function:unrelated()' => ['relation:z']
        }
      )

      expect(outline(sections)).to eq(
        [
          [:tables, :tables, ['z']], [:views, :tables, ['current']], [:functions, :tables, ['setting']], [:tables, :tables, %w[a b]],
          [:views, :views, ['other']], [:functions, :views, ['unrelated']]
        ]
      )
      expect(levels(sections, :tables)).to eq([['z', 0], ['current', 1], ['setting', 2], ['a', 3], ['b', 0]])
      expect(sections.map(&:preamble)).to eq(["SET default_tablespace = '';", nil, nil, nil, nil, nil])
    end

    it 'moves a default an inheritance child overrides after the function that needs the child' do
      child = table('child', inherits: ['parent'], column_settings: [{ column: 'id', default: 'highest()', storage: 'MAIN' }])
      sections = build(
        tables: [child, table('parent')], functions: [function('highest')],
        dependencies: {
          'relation:child' => %w[relation:parent default:child.id], 'default:child.id' => ['function:highest()'], 'function:highest()' => ['relation:child']
        }
      )
      statements = sections.flat_map(&:statements).map(&:sql)

      expect(outline(sections)).to eq([[:tables, :tables, %w[parent child]], [:functions, :tables, ['highest']], [:tables, :tables, ['child']]])
      expect(statements[1]).to end_with('ALTER TABLE ONLY "child" ALTER COLUMN "id" SET STORAGE MAIN;')
      expect(statements[1]).not_to include('highest')
      expect(statements.last).to eq('ALTER TABLE "child" ALTER COLUMN "id" SET DEFAULT highest();')
    end

    it 'adds a default and a check after the function they call when that needs the table itself' do
      columns = [{ name: 'number', type: 'integer', nullable: false, default: 'next_number()' }, { name: 'rate', type: 'integer', nullable: true, default: '1' }]
      constraints = [{ name: 'valid', type: :check, definition: 'CHECK (valid(orders.*))' }, { name: 'positive', type: :check, definition: 'CHECK ((id > 0))' }]
      sections = build(
        tables: [table('orders', columns:, constraints:), table('payments')], functions: [function('next_number'), function('valid', arguments: 'orders')],
        dependencies: {
          'relation:orders' => %w[check:orders.valid default:orders.number], 'default:orders.number' => ['function:next_number()'],
          'check:orders.valid' => ['function:valid(orders)'], 'function:next_number()' => ['relation:orders'], 'function:valid(orders)' => ['relation:orders']
        }
      )

      expect(outline(sections)).to eq(
        [
          [:tables, :tables, %w[orders payments]], [:functions, :tables, ['next_number']], [:tables, :tables, ['orders']],
          [:functions, :tables, ['valid']], [:tables, :tables, ['orders']]
        ]
      )
      expect(sections[0].statements.first.sql).to eq(<<~SQL.chomp)
        CREATE TABLE IF NOT EXISTS "orders" (
          "id" integer,
          "number" integer NOT NULL,
          "rate" integer DEFAULT 1,
          CONSTRAINT "positive" CHECK ((id > 0))
        );
      SQL
      expect(sections[2].statements.sole.sql).to eq('ALTER TABLE "orders" ALTER COLUMN "number" SET DEFAULT next_number();')
      expect(sections[4].statements.sole.sql).to eq('ALTER TABLE "orders" ADD CONSTRAINT "valid" CHECK (valid(orders.*));')
      expect(levels(sections, :tables)).to eq([['orders', 0], ['payments', 0], ['next_number', 1], ['orders', 2], ['valid', 1], ['orders', 2]])
      expect(logger).not_to have_received(:warn)
    end
  end

  # SET DEFAULT on the parent reaches the child, which then needs its own default again
  it 'adds a default to a parent once its children exist, then their own' do
    sections = build(
      tables: [
        table('child', inherits: ['parent'], column_settings: [{ column: 'number', default: '7' }]),
        table('parent', columns: [{ name: 'number', type: 'integer', nullable: true, default: 'highest()' }])
      ],
      functions: [function('highest')],
      dependencies: {
        'default:parent.number' => ['function:highest()'], 'function:highest()' => ['relation:child'],
        'relation:child' => ['relation:parent'], 'relation:parent' => ['default:parent.number']
      }
    )

    expect(outline(sections)).to eq([[:tables, :tables, %w[parent child]], [:functions, :tables, ['highest']], [:tables, :tables, %w[parent child]]])
    expect(sections.last.statements.map(&:sql))
      .to eq(['ALTER TABLE "parent" ALTER COLUMN "number" SET DEFAULT highest();', 'ALTER TABLE "child" ALTER COLUMN "number" SET DEFAULT 7;'])
    expect(sections.last.statements.map(&:level)).to eq([3, 4])
    expect(logger).not_to have_received(:warn)
  end

  describe 'indexes' do
    it 'are preceded by a function that needs their table, and followed by the settings that name them' do
      index = ->(name) { { name:, table: 'orders', definition: "CREATE INDEX #{name}" } }
      sections = build(
        tables: [table('orders')], functions: [function('total', arguments: 'orders')], indexes: [index['orders_id'], index['orders_total']],
        table_settings: [{ table: 'orders', cluster_index: 'orders_total' }],
        dependencies: { 'index:orders_total' => ['function:total(orders)'], 'function:total(orders)' => ['relation:orders'] }
      )

      expect(outline(sections)).to eq(
        [
          [:tables, :tables, ['orders']], [:indexes, :indexes, ['orders']], [:functions, :indexes, ['total']],
          [:indexes, :indexes, ['orders']], [:table_settings, :indexes, ['orders']]
        ]
      )
      expect(levels(sections, :indexes)).to eq([['orders', 0], ['total', 0], ['orders', 1], ['orders', 2]])
    end
  end

  describe 'types' do
    it 'sit above the collations and text search objects they use' do
      sections = build(
        collations: [{ name: 'z_german', provider: 'icu', locale: 'de', deterministic: true }],
        text_search_objects: [
          { type: 'dictionary', name: 'z_words', template: %w[pg_catalog simple], options: nil },
          { type: 'dictionary', name: 'a_synonyms', template: %w[pg_catalog thesaurus], options: "dictfile = 'x', dictionary = 'z_words'" }
        ],
        custom_types: [type('a_name', 'domain'), type('kind')], dependencies: { 'type:a_name' => ['collation:z_german'] }
      )

      expect(outline(sections)).to eq(
        [
          [:collations, :types, ['z_german']], [:text_search, :types, %w[z_words a_synonyms]],
          [:types, :types, ['kind']], [:domains, :types, ['a_name']]
        ]
      )
      expect(levels(sections, :types)).to eq([['z_german', 0], ['z_words', 0], ['a_synonyms', 1], ['kind', 0], ['a_name', 1]])
    end

    it 'get a check after the function it calls when that needs a table with a column of the domain' do
      code = type('code', 'domain').merge(schema: 'public', constraints: %w[known short].map { |name| { name:, definition: "CHECK (#{name}(VALUE))" } })
      sections = build(
        tables: [table('codes'), table('orders')], custom_types: [code], functions: %w[known short].map { |name| function(name, arguments: 'text') },
        dependencies: {
          'type:code' => %w[check:code.known check:code.short], 'check:code.known' => ['function:known(text)'], 'check:code.short' => ['function:short(text)'],
          'function:known(text)' => ['relation:codes'], 'relation:codes' => ['type:code'], 'relation:orders' => ['type:code']
        }
      )

      expect(outline(sections)).to eq(
        [
          [:functions, :functions, ['short']], [:domains, :functions, ['code']], [:tables, :tables, ['codes']],
          [:functions, :tables, ['known']], [:domains, :tables, ['code']], [:tables, :tables, ['orders']]
        ]
      )
      expect(sections[1].statements.sole.sql).to eq('CREATE DOMAIN "code" AS integer CONSTRAINT "short" CHECK (short(VALUE));')
      expect(sections[4].statements.sole).to have_attributes(sql: 'ALTER DOMAIN "public"."code" ADD CONSTRAINT "known" CHECK (known(VALUE));', level: 2)
      expect(logger).not_to have_received(:warn)
    end

    # PostgreSQL adds no check to a domain while a table has an array or a composite type of it
    it 'get such a check before the tables and types that use the domain, if it does not need them' do
      code = type('code', 'domain').merge(schema: 'public', constraints: [{ name: 'known', definition: 'CHECK (known(VALUE))' }])
      sections = build(
        tables: [table('a_lists'), table('b_pairs'), table('codes')], custom_types: [code, type('pair', 'composite')], functions: [function('known', arguments: 'text')],
        dependencies: {
          'type:code' => ['check:code.known'], 'check:code.known' => ['function:known(text)'], 'function:known(text)' => ['relation:codes'],
          'relation:codes' => ['type:code'], 'relation:a_lists' => ['type:code'], 'type:pair' => ['type:code'], 'relation:b_pairs' => ['type:pair']
        }
      )

      names = sections.flat_map(&:statements).map(&:name)
      expect(names).to eq(%w[code codes known code a_lists pair b_pairs])
      expect(logger).not_to have_received(:warn)
    end

    # Each check needs a table that the other one would have to come before
    it 'do not need each other because of two such checks' do
      code = type('code', 'domain').merge(schema: 'public', constraints: %w[one two].map { |name| { name:, definition: "CHECK (#{name}(VALUE))" } })
      build(
        tables: [table('a'), table('b')], custom_types: [code], functions: %w[one two].map { |name| function(name, arguments: 'text') },
        dependencies: {
          'type:code' => %w[check:code.one check:code.two], 'check:code.one' => ['function:one(text)'], 'check:code.two' => ['function:two(text)'],
          'function:one(text)' => ['relation:a'], 'function:two(text)' => ['relation:b'], 'relation:a' => ['type:code'], 'relation:b' => ['type:code']
        }
      )

      expect(logger).not_to have_received(:warn)
    end

    it 'get a default after the function it calls when that returns the domain' do
      code = type('code', 'domain').merge(schema: 'public', default: 'next_code()')
      sections = build(
        custom_types: [code], functions: [function('next_code')],
        dependencies: { 'type:code' => ['domain_default:code'], 'domain_default:code' => ['function:next_code()'], 'function:next_code()' => ['type:code'] }
      )

      expect(sections.flat_map(&:statements).map(&:sql)).to eq(
        ['CREATE DOMAIN "code" AS integer;', 'CREATE FUNCTION next_code();', 'ALTER DOMAIN "public"."code" SET DEFAULT next_code();']
      )
      expect(logger).not_to have_received(:warn)
    end

    it 'are created after the tables when they use a row type' do
      sections = build(tables: [table('orders')], custom_types: [type('pair', 'composite')], dependencies: { 'type:pair' => ['relation:orders'] })

      expect(outline(sections)).to eq([[:tables, :tables, ['orders']], [:types, :views, ['pair']]])
    end
  end

  describe 'views' do
    # The order dumps have had all along: dependencies on other views first, then those on materialized views
    it 'are sorted by themselves before materialized views come in' do
      sections = build(
        views: [view('a_report'), view('z_base')], materialized_views: [view('totals')],
        dependencies: { 'relation:a_report' => %w[relation:totals relation:z_base] }
      )

      expect(outline(sections)).to eq([[:views, :views, ['z_base']], [:materialized_views, :views, ['totals']], [:views, :views, ['a_report']]])
    end

    # MySQL checks what a view names when it is created, but not what a routine names
    it 'do not pull routines out of 03_functions when only the views report dependencies' do
      sections = build(
        functions: [function('count_orders')], tables: [table('orders')], views: [view('a_report'), view('z_base')],
        dependencies: { 'relation:a_report' => ['function:count_orders()', 'relation:orders', 'relation:z_base'] }
      )

      expect(outline(sections))
        .to eq([[:functions, :functions, ['count_orders']], [:tables, :tables, ['orders']], [:views, :views, %w[z_base a_report]]])
      expect(levels(sections, :views)).to eq([['z_base', 0], ['a_report', 1]])
    end
  end

  describe 'a view whose default calls a function that needs the view' do
    let(:lists) do
      {
        tables: [table('a'), table('z')], functions: [function('highest')],
        views: [{ name: 'numbers', definition: 'SELECT 1', column_defaults: [{ column: 'n', default: 'highest()' }, { column: 'm', default: '7' }] }],
        dependencies: {
          'relation:numbers' => %w[default:numbers.n relation:z], 'default:numbers.n' => ['function:highest()'], 'function:highest()' => ['relation:numbers']
        }
      }
    end

    it 'gets the default after the function' do
      sections = build(lists)

      expect(outline(sections)).to eq(
        [[:tables, :tables, %w[a z]], [:views, :views, ['numbers']], [:functions, :views, ['highest']], [:views, :views, ['numbers']]]
      )
      expect(sections.drop(1).flat_map(&:statements).map(&:sql)).to eq(
        [
          "CREATE OR REPLACE VIEW \"numbers\" AS\nSELECT 1;\nALTER VIEW \"numbers\" ALTER COLUMN \"m\" SET DEFAULT 7;",
          'CREATE FUNCTION highest();', 'ALTER VIEW "numbers" ALTER COLUMN "n" SET DEFAULT highest();'
        ]
      )
      expect(levels(sections, :views)).to eq([['numbers', 0], ['highest', 1], ['numbers', 2]])
      expect(logger).not_to have_received(:warn)
    end

    it 'gets it with the other views when a table needed the view' do
      lists[:dependencies]['relation:a'] = ['relation:numbers']

      expect(outline(build(lists))).to eq(
        [
          [:tables, :tables, ['z']], [:views, :tables, ['numbers']], [:tables, :tables, ['a']],
          [:functions, :views, ['highest']], [:views, :views, ['numbers']]
        ]
      )
    end
  end

  it 'creates an index of a materialized view after the function that takes a row of it, then its statistics and settings' do
    index = ->(name) { { name:, table: 'totals', definition: "CREATE INDEX #{name}" } }
    totals = view('totals').merge(indexes: [index['by_id'], index['by_label']], cluster_index: 'by_label', statistics: [{ name: 's', table: 'totals', definition: 'CREATE STATISTICS s' }])
    sections = build(
      materialized_views: [totals], functions: [function('label', arguments: 'totals')],
      dependencies: {
        'relation:totals' => %w[view_index:by_label view_statistics:s], 'view_index:by_label' => ['function:label(totals)'],
        'view_statistics:s' => ['function:label(totals)'], 'function:label(totals)' => ['relation:totals']
      }
    )

    expect(outline(sections)).to eq(
      [
        [:materialized_views, :views, ['totals']], [:functions, :views, ['label']], [:indexes, :views, ['totals']],
        [:statistics, :views, ['totals']], [:table_settings, :views, ['totals']]
      ]
    )
    expect(sections.flat_map(&:statements).map(&:sql)).to eq(
      [
        "CREATE MATERIALIZED VIEW IF NOT EXISTS \"totals\" AS\nSELECT 1;\n\nCREATE INDEX by_id;", 'CREATE FUNCTION label(totals);',
        'CREATE INDEX by_label;', 'CREATE STATISTICS s;', 'ALTER TABLE "totals" CLUSTER ON "by_label";'
      ]
    )
    expect(levels(sections, :views).map(&:last)).to eq([0, 1, 2, 2, 3])
    expect(logger).not_to have_received(:warn)
  end

  # INSTEAD OF triggers and ON INSERT rules
  it 'leaves out the triggers and rules of a view with the views' do
    trigger = ->(name) { { name: 'touch', table_name: name, schema: 'public', definition: "CREATE TRIGGER touch ON #{name}", enabled: 'O' } }
    rule = ->(name) { { name: 'keep', table: name, schema: 'public', definition: "CREATE RULE keep ON #{name};", enabled: 'O' } }
    lists = { views: [view('v')], triggers: [trigger['t'], trigger['v']], rules: [rule['t'], rule['v']] }

    expect(outline(build(lists))).to eq([[:views, :views, ['v']], [:triggers, :triggers, %w[t v]], [:rules, :triggers, %w[t v]]])
    config.include_views = false
    expect(outline(build(lists))).to eq([[:triggers, :triggers, ['t']], [:rules, :triggers, ['t']]])
  end

  it 'logs objects that need each other and still dumps them' do
    sections = build(functions: [function('a'), function('b')], dependencies: { 'function:a()' => ['function:b()'], 'function:b()' => ['function:a()'] })

    expect(outline(sections)).to eq([[:functions, :functions, %w[b a]]])
    expect(logger).to have_received(:warn)
      .with('Circular dependency, the dump cannot be loaded in any order of these objects: function:a(), function:b()').once
  end

  # Random schemas, whose names say nothing about the order of creation. The generators return
  # the objects themselves, for a simulated database to create.
  describe 'random schemas' do
    # Kind of object => list it is fetched with
    let(:lists_by_kind) do
      {
        type: :custom_types, domain: :custom_types, function: :functions, table: :tables,
        index: :indexes, view: :views, materialized_view: :materialized_views, sequence: :sequences
      }
    end
    # Kind of object => kinds it may need
    let(:needs) do
      queryable = lists_by_kind.keys - %i[index sequence]
      {
        type: %i[type domain table], domain: %i[type domain function sequence], function: [*queryable, :sequence],
        table: %i[type domain function table], index: [:function], sequence: [], view: queryable, materialized_view: queryable
      }
    end

    before do
      BetterStructureSql::Generators::Base.descendants.each do |generator|
        allow_any_instance_of(generator).to receive(:generate) { |_, object| object }
      end
    end

    # Objects in the order somebody created them: each only needs earlier ones
    def random_schema(random)
      names = ('aa'..'zz').to_a.sample(random.rand(2..30), random:)
      schema = names.each_with_object({}) do |name, objects|
        kind = [*needs.keys, :table, :table, :function].sample(random:)
        key = { type: "type:#{name}", domain: "type:#{name}", function: "function:#{name}()", index: "index:#{name}" }.fetch(kind, "relation:#{name}")
        candidates = objects.values.select { |object| needs.fetch(kind).include?(object[:kind]) }
        objects[key] = { key:, kind:, name:, table: name, type: kind.to_s, arguments: '', needs: candidates.sample(random.rand(0..3), random:).pluck(:key) }
        make_table(objects[key], objects.values, random) if kind == :table
      end
      schema.values.select { |object| object[:kind] == :table }.each { |table| add_parts(table, table[:inherits].map { |name| schema["relation:#{name}"] }, schema, random) }
      schema.values.select { |object| object[:kind] == :view }.each { |view| add_default(view, schema, random) }
      schema.values.select { |object| object[:kind] == :domain }.each { |domain| add_domain_parts(domain, schema, random) }
      schema
    end

    # A child of other tables, a partitioned table or neither
    def make_table(table, objects, random)
      parents = objects.select { |object| object[:kind] == :table && object[:key] != table[:key] && object[:partitions].empty? }
      table[:inherits] = parents.sample([0, 0, 1, 1, 2].sample(random:), random:).pluck(:name)
      table[:needs] |= table[:inherits].map { |name| "relation:#{name}" }
      table[:partitions] = table[:inherits].empty? && random.rand < 0.4 ? partitions_of(table, random) : []
    end

    def partitions_of(table, random)
      Array.new(random.rand(1..3)) do |index|
        { name: "#{table[:name]}#{index}" }.tap { |partition| partition[:partitions] = random.rand < 0.3 ? partitions_of(partition, random) : [] }
      end
    end

    # Defaults and checks, set when every function existed: these may need the table itself.
    # :default and :checks are what the table has in the end, the rest is what the adapter reports.
    def add_parts(table, parents, schema, random, partition: false)
      functions = schema.keys.grep(/\Afunction:/)
      inherited = parents.filter_map { |parent| parent[:default] }.first
      table[:default] = [inherited, inherited, nil, '7', functions.sample(random:)].sample(random:)
      checks = functions.any? && random.rand < 0.3 ? [{ name: "#{table[:name]}_check", type: :check, definition: functions.sample(random:) }] : []
      brought = parents.flat_map { |parent| parent[:checks] }.uniq
      table.merge!(checks: checks + brought, constraints: checks, column_settings: [], columns: [{ name: 'v', default: table[:default] }])
      if partition
        table[:attached] = table[:default] != inherited || random.rand < 0.5
        table[:constraints] = checks + brought if table[:attached]
      elsif parents.any?
        table[:columns] = [] if (hidden = random.rand < 0.7)
        table[:column_settings] = [{ column: 'v', default: table[:default] }] if table[:default] != inherited && (hidden || table[:default].nil?)
      end
      table[:partitions].each { |child| add_parts(child, [table], schema, random, partition: true) }
    end

    # Of a column of a view: may call a function that needs the view
    def add_default(view, schema, random)
      function = schema.keys.grep(/\Afunction:/).sample(random:)
      view.merge!(default: function, column_defaults: [{ column: 'v', default: function }]) if function && random.rand < 0.5
    end

    # Set when everything existed: what one needs may need the domain itself
    def add_domain_parts(domain, schema, random)
      candidates = schema.keys.grep(/\A(?:function|type):/).sample(random.rand(0..3), random:)
      domain[:default] = candidates.pop if random.rand < 0.5
      domain[:constraints] = candidates.each_with_index.map { |needed, index| { name: "#{domain[:name]}#{index}", definition: needed } }
    end

    def members(table) = [table, *table[:partitions].flat_map { |partition| members(partition) }]

    # As the PostgreSQL adapter reports them: parts of a partition count for the root table
    def dependencies_of(schema)
      schema.values.each_with_object({}) do |object, dependencies|
        dependencies[object[:key]] = object[:needs].dup
        if object[:default] && object[:kind] == :view
          dependencies[object[:key]] |= ["default:#{object[:name]}.v"]
          dependencies["default:#{object[:name]}.v"] = [object[:default]]
        end
        if object[:default] && object[:kind] == :domain
          dependencies[object[:key]] |= ["domain_default:#{object[:name]}"]
          dependencies["domain_default:#{object[:name]}"] = [object[:default]]
        end
        Array(object[:constraints]).each do |check|
          next unless object[:kind] == :domain

          dependencies[object[:key]] |= [key = "check:#{object[:name]}.#{check[:name]}"]
          dependencies[key] = [check[:definition]]
        end
        next unless object[:kind] == :table

        members(object).each do |member|
          parts = member[:checks].map { |check| ["check:#{object[:name]}.#{check[:name]}", check[:definition]] } << ["default:#{object[:name]}.v", member[:default]]
          parts.select { |_, function| function&.start_with?('function:') }.each do |key, function|
            dependencies[object[:key]] |= [key]
            dependencies[key] = Array(dependencies[key]) | [function]
          end
        end
      end.transform_values(&:sort)
    end

    def expect_loads(objects, schema, seed)
      database = SimulatedDatabase.new
      expect { objects.each { |object| database.execute(object) } }.not_to raise_error, "seed #{seed}"
      tables = schema.values.select { |object| object[:kind] == :table }.flat_map { |table| members(table) }
      views = schema.values.select { |object| object[:kind] == :view }

      expect(database.keys).to eq(schema.keys.to_set), "seed #{seed}"
      expect(database.defaults).to eq((tables + views).to_h { |relation| [relation[:name], relation[:default]] }), "seed #{seed}"
      expect(database.checks.transform_values(&:sort)).to eq(tables.to_h { |table| [table[:name], table[:checks].pluck(:name).sort] }), "seed #{seed}"
      domains = schema.values.select { |object| object[:kind] == :domain }
      expect(database.domain_defaults).to eq(domains.to_h { |domain| [domain[:name], domain[:default]] }), "seed #{seed}"
      expect(database.domain_checks).to eq(domains.to_h { |domain| [domain[:name], domain[:constraints].to_set { |check| check[:name] }] }), "seed #{seed}"
    end

    it 'load in the order of a single file, and by directory, level and name' do
      300.times do |seed|
        schema = random_schema(Random.new(seed))
        lists = schema.values.sort_by { |object| object[:name] }.group_by { |object| lists_by_kind.fetch(object[:kind]) }
        sections = build(**lists, dependencies: dependencies_of(schema))

        by_directory = sections.group_by { |section| BetterStructureSql::FileWriter::SECTION_DIRECTORIES.fetch(section.directory) }.sort
        # Statements of one level and name share a file, in their order
        by_level = by_directory.flat_map do |_, group|
          group.flat_map(&:statements).each_with_index.sort_by { |statement, index| [statement.level, statement.name, index] }.map(&:first)
        end

        expect_loads(sections.flat_map(&:statements).map(&:sql), schema, seed)
        expect_loads(by_level.map(&:sql), schema, seed)
      end
      expect(logger).not_to have_received(:warn)
    end
  end

  it 'has no section for indexes and foreign keys that CREATE TABLE carries' do
    index = { table: 'orders', name: 'i', definition: 'CREATE INDEX i ON orders (id)' }
    foreign_key = { table: 'orders', name: 'f', definition: 'FOREIGN KEY (id) REFERENCES users (id)' }
    lists = { tables: [table('orders')], indexes: [index], foreign_keys: [foreign_key] }

    expect(build(lists).map(&:kind)).to eq(%i[tables indexes foreign_keys])
    allow_any_instance_of(adapter_class).to receive_messages(inline_indexes?: true, inline_foreign_keys?: true)
    expect(build(lists).map(&:kind)).to eq(%i[tables])
  end
end
