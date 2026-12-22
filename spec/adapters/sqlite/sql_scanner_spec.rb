# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../lib/better_structure_sql/adapters/sqlite_adapter'

RSpec.describe BetterStructureSql::Adapters::Sqlite::SqlScanner do
  subject(:scanner) { Object.new.extend(described_class) }

  def scan(method, ...)
    scanner.send(method, ...)
  end

  it 'splits SQL into tokens that join to the same text' do
    sql = <<~SQL
      CREATE TABLE "a""(" (`b``,` größe, [c d] 'it''s -- (', -- x ' (
        e /* ) " */ x'0F' $1 <> 📏 1.5)
    SQL

    tokens = scan(:sql_tokens, sql)

    expect(tokens.join).to eq(sql)
    expect(tokens).to include('"a""("', '`b``,`', 'größe', '[c d]', "'it''s -- ('", "-- x ' (", '/* ) " */', '📏')
  end

  it 'returns the elements of a table without the comments before them' do
    elements = scan(:table_elements, "CREATE TABLE t (a decimal(10, 2), -- first, (\n b TEXT /* , */, CHECK (a IN (1, 2)))")

    expect(elements.map(&:join)).to eq(['a decimal(10, 2)', 'b TEXT /* , */', 'CHECK (a IN (1, 2))'])
  end

  it 'raises when a parenthesis is never closed' do
    expect { scan(:parenthesized, ['a', '(', '(', ')'], 1) }.to raise_error(BetterStructureSql::IntrospectionError, 'Unbalanced parentheses in: a(()')
  end

  it 'unquotes identifiers' do
    names = ['plain', '"a""b"', '`a``b`', '[a"b]', "'a''b'"].map { |token| scan(:identifier_name, token) }

    expect(names).to eq(['plain', 'a"b', 'a`b', 'a"b', "a'b"])
  end

  it 'breaks the line only after a final line comment' do
    statements = ['SELECT 1 -- one', 'SELECT 1 /* -- */', "SELECT '-- one'", "SELECT -- one\n1"]

    expect(statements.map { |sql| scan(:terminable, sql) }).to eq(["SELECT 1 -- one\n", *statements.drop(1)])
  end
end
