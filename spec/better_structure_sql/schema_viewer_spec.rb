# frozen_string_literal: true

require 'spec_helper'
require 'open3'

# The part of the viewer script that finds the objects of a schema, run by Node.js: the rest needs a browser
RSpec.describe 'Outline of the schema viewer' do
  let(:script) { File.read(File.expand_path('../../app/views/layouts/better_structure_sql/_schema_viewer.js.erb', __dir__)) }
  let(:lexer)  { script[%r{^  // Lexer\..*?^  lex\(text, 0, false\);$}m] }

  before { skip 'needs Node.js' unless system('node', '--version', out: File::NULL) }

  # @return [Array<Array(String, String)>] Kind and name of every entry
  def outline(sql)
    output, status = Open3.capture2('node', stdin_data: <<~JS)
      const text = #{JSON.generate(sql)};
      const pane = { dataset: { format: 'sql' } };
      const lineAt = () => 1;
      #{lexer}
      console.log(JSON.stringify(objects.map(({ kind, name }) => [kind, name])));
    JS
    raise "node: #{status}" unless status.success?

    JSON.parse(output)
  end

  # The history link of an entry passes its kind and name on
  def expect_history_of_each(sql, dialect)
    keys = BetterStructureSql::SchemaDiff.objects(BetterStructureSql::SchemaDiff.statements(sql, dialect), dialect).keys
    entries = outline(sql)
    found = entries.map { |kind, name| keys.select { |key| key.object_type == kind && key.named?(name) } }

    expect(found).to eq(keys.zip)
  end

  it 'lists views with the clauses MySQL puts before VIEW' do
    sql = <<~SQL
      CREATE VIEW `plain` AS SELECT 1;
      CREATE OR REPLACE ALGORITHM = MERGE SQL SECURITY INVOKER VIEW `merged` AS SELECT 1;
      CREATE ALGORITHM=UNDEFINED DEFINER=`root`@`%` SQL SECURITY DEFINER VIEW `defined` AS SELECT 1;
    SQL

    expect(outline(sql)).to eq([%w[view plain], %w[view merged], %w[view defined]])
    expect_history_of_each(sql, :mysql)
  end

  it 'tells names apart that differ only in a quote' do
    sql = <<~SQL
      CREATE TABLE "a""b" (id bigint);
      CREATE TABLE "ab" (id bigint);
      CREATE TABLE public."Order items" (id bigint);
      CREATE FUNCTION "public"."total"(id bigint) RETURNS bigint LANGUAGE sql AS $$ SELECT 1 $$;
    SQL

    expect(outline(sql)).to eq([%w[table a"b], %w[table ab], ['table', 'Order items'], %w[function total]])
    expect_history_of_each(sql, :postgresql)
    expect(outline("CREATE TABLE `a``b` (id int);\n")).to eq([%w[table a`b]])
  end
end
