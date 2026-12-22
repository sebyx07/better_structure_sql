# frozen_string_literal: true

require 'spec_helper'

RSpec.describe BetterStructureSql::Section do
  def section(kind, *sqls, **)
    statements = sqls.map { |sql| BetterStructureSql::Statement.new(name: 'a', sql:) }
    described_class.new(kind:, statements:, **)
  end

  describe '#to_sql' do
    it 'puts a blank line before the title and parts the statements as the kind asks for' do
      expect(section(:indexes, 'CREATE INDEX a;', 'CREATE INDEX b;').to_sql).to eq("\n\n-- Indexes\nCREATE INDEX a;\nCREATE INDEX b;")
      expect(section(:views, 'CREATE VIEW a;', 'CREATE VIEW b;').to_sql).to eq("\n\n-- Views\n\nCREATE VIEW a;\n\nCREATE VIEW b;")
    end

    it 'puts the preamble before the title' do
      expect(section(:tables, 'CREATE TABLE a ();', preamble: "SET default_tablespace = '';").to_sql)
        .to eq("\n\nSET default_tablespace = '';\n\n-- Tables\n\nCREATE TABLE a ();")
    end

    it 'leaves the blank line out before a title of one word without spacing' do
      expect(section(:tables, 'CREATE TABLE a ();', preamble: 'SET a = 1;').to_sql(spacing: false))
        .to eq("\n\nSET a = 1;\n-- Tables\n\nCREATE TABLE a ();")
      expect(section(:foreign_keys, 'ALTER TABLE a;').to_sql(spacing: false)).to eq("\n\n-- Foreign Keys\nALTER TABLE a;")
    end

    it 'does not touch the text of a statement' do
      sql = "CREATE FUNCTION f() RETURNS text AS $$\nBEGIN  \n\n\n\n  -- Tables\n  RETURN 'a';\nEND;  \n$$ LANGUAGE plpgsql;"

      expect(section(:functions, sql).to_sql(spacing: false)).to eq("\n-- Functions\n\n#{sql}")
    end
  end
end
