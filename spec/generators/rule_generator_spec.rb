# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::RuleGenerator do
  include_context 'with a generator'

  let(:definition) { "CREATE RULE keep AS\n    ON DELETE TO public.documents DO INSTEAD NOTHING;" }

  def rule(**overrides)
    { schema: 'public', table: 'documents', name: 'keep', definition:, enabled: 'O', comment: nil }.merge(overrides)
  end

  describe '#generate' do
    it 'leaves a rule in the default firing mode as PostgreSQL defines it' do
      expect(generator.generate(rule)).to eq(definition)
    end

    { 'A' => 'ENABLE ALWAYS', 'R' => 'ENABLE REPLICA', 'D' => 'DISABLE' }.each do |mode, action|
      it "preserves firing mode #{mode} after creating the rule" do
        expect(generator.generate(rule(schema: 'odd"schema', table: 'odd"table', name: 'odd"rule', enabled: mode))).to eq(<<~SQL.strip)
          #{definition}
          ALTER TABLE ONLY "odd""schema"."odd""table" #{action} RULE "odd""rule";
        SQL
      end
    end

    it 'writes the comment with the rule' do
      expect(generator.generate(rule(enabled: 'D', comment: "Don't delete"))).to eq(<<~SQL.strip)
        #{definition}
        ALTER TABLE ONLY "public"."documents" DISABLE RULE "keep";
        COMMENT ON RULE "keep" ON "public"."documents" IS 'Don''t delete';
      SQL
    end

    it 'leaves the comment out when comments are not dumped' do
      config.include_comments = false

      expect(generator.generate(rule(comment: 'x'))).to eq(definition)
    end
  end
end
