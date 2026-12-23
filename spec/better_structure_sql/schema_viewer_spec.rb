# frozen_string_literal: true

require 'spec_helper'
require 'open3'

# The part of the viewer script that finds the objects of a schema, run by Node.js: the rest needs a browser
RSpec.describe 'Outline of the schema viewer' do
  let(:script) { File.read(File.expand_path('../../app/views/layouts/better_structure_sql/_schema_viewer.js.erb', __dir__)) }
  let(:lexer)  { script[%r{^  // Lexer\..*?^  lex\(text, 0, false\);$}m] }

  before { skip 'needs Node.js' unless system('node', '--version', out: File::NULL) }

  # @return [Array<Array(String, String, String)>] Kind and name of every entry, and the name for the history page
  def outline(sql)
    output, status = Open3.capture2('node', stdin_data: <<~JS)
      const text = #{JSON.generate(sql)};
      const pane = { dataset: { format: 'sql' } };
      const lineAt = () => 1;
      #{lexer}
      console.log(JSON.stringify(objects.map(({ kind, name, key }) => [kind, name, key])));
    JS
    raise "node: #{status}" unless status.success?

    JSON.parse(output)
  end

  def labels(sql)
    outline(sql).map { |kind, name, _| [kind, name] }
  end

  # The history link of an entry passes its kind and key on
  def expect_history_of_each(sql, dialect)
    keys = BetterStructureSql::SchemaDiff.objects(BetterStructureSql::SchemaDiff.statements(sql, dialect), dialect).keys
    entries = outline(sql)
    found = entries.map { |kind, _, name| keys.select { |key| key.object_type == kind && key.named?(name) } }

    expect(found).to eq(keys.zip)
  end

  it 'lists views with the clauses MySQL puts before VIEW' do
    sql = <<~SQL
      CREATE VIEW `plain` AS SELECT 1;
      CREATE OR REPLACE ALGORITHM = MERGE SQL SECURITY INVOKER VIEW `merged` AS SELECT 1;
      CREATE ALGORITHM=UNDEFINED DEFINER=`root`@`%` SQL SECURITY DEFINER VIEW `defined` AS SELECT 1;
      CREATE DEFINER=`report user`@`%` SQL SECURITY DEFINER VIEW `reported` AS SELECT 1;
      CREATE DEFINER = 'report user'@'%' VIEW `quoted` AS SELECT 1;
    SQL

    expect(labels(sql)).to eq([%w[view plain], %w[view merged], %w[view defined], %w[view reported], %w[view quoted]])
    expect_history_of_each(sql, :mysql)
  end

  it 'names the kind of a foreign table and a materialized view as the history does' do
    sql = <<~SQL
      CREATE FOREIGN TABLE remote_users (id bigint) SERVER other;
      CREATE MATERIALIZED VIEW totals AS SELECT 1;
      CREATE UNLOGGED TABLE queue (id bigint);
    SQL

    expect(labels(sql)).to eq([['foreign table', 'remote_users'], ['materialized view', 'totals'], %w[table queue]])
    expect_history_of_each(sql, :postgresql)
  end

  it 'reads the name of a MySQL table with its schema, and one in brackets, as SQLite keeps it' do
    sql = "CREATE TABLE `public`.`orders` (id int);\nCREATE TABLE public.items (id int);\n"

    expect(labels(sql)).to eq([%w[table orders], %w[table items]])
    expect_history_of_each(sql, :mysql)
    expect(labels('CREATE TABLE [Order items] (id int);')).to eq([['table', 'Order items']])
    expect_history_of_each('CREATE TABLE [Order items] (id int);', :sqlite)
    expect(labels('CREATE TABLE [public].[orders] (id int);')).to eq([%w[table orders]])
    expect_history_of_each('CREATE TABLE [public].orders (id int);', :sqlite)
  end

  it 'tells a name that begins with "public." from one in the schema public' do
    sql = <<~SQL
      CREATE TABLE "public.orders" (id bigint);
      CREATE TABLE public.orders (id bigint);
      CREATE TABLE "public"."public.items" (id bigint);
      CREATE TABLE "sales.orders" (id bigint);
      CREATE TABLE sales.orders (id bigint);
      CREATE TABLE """sales.orders""" (id bigint);
      CREATE TABLE foo$public.orders (id bigint);
    SQL

    expect(labels(sql)).to eq([
      %w[table public.orders], %w[table orders], %w[table public.items], %w[table sales.orders], %w[table sales.orders],
      ['table', '"sales.orders"'], %w[table foo$public.orders]
    ])
    expect_history_of_each(sql, :postgresql)
  end

  it 'tells names apart that differ only in a quote' do
    sql = <<~SQL
      CREATE TABLE "a""b" (id bigint);
      CREATE TABLE "ab" (id bigint);
      CREATE TABLE public."Order items" (id bigint);
      CREATE FUNCTION "public"."total"(id bigint) RETURNS bigint LANGUAGE sql AS $$ SELECT 1 $$;
    SQL

    expect(labels(sql)).to eq([%w[table a"b], %w[table ab], ['table', 'Order items'], %w[function total]])
    expect_history_of_each(sql, :postgresql)
    expect(labels("CREATE TABLE `a``b` (id int);\n")).to eq([%w[table a`b]])
  end
end
