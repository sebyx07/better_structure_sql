# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::CollationGenerator do
  include_context 'with a generator'

  let(:case_insensitive) do
    { name: 'case_insensitive', schema: 'public', provider: 'icu', deterministic: false, locale: 'und-u-ks-level2',
      lc_collate: nil, lc_ctype: nil, rules: nil, comment: nil }
  end

  describe '#generate' do
    it 'renders a non-deterministic ICU collation' do
      expect(generator.generate(case_insensitive)).to eq(
        %(CREATE COLLATION "case_insensitive" (PROVIDER = icu, LOCALE = 'und-u-ks-level2', DETERMINISTIC = false);)
      )
    end

    it 'renders the two locale settings of a libc collation when they differ' do
      collation = { name: 'Mixed "libc"', schema: 'app', provider: 'libc', deterministic: true, locale: nil,
                    lc_collate: 'C', lc_ctype: 'en_US.utf8', rules: nil, comment: nil }

      expect(generator.generate(collation)).to eq(
        %(CREATE COLLATION "app"."Mixed ""libc""" (PROVIDER = libc, LC_COLLATE = 'C', LC_CTYPE = 'en_US.utf8');)
      )
    end

    it 'escapes tailoring rules' do
      collation = case_insensitive.merge(name: 'ruled', deterministic: true, locale: 'und', rules: "& a < '-' < b")

      expect(generator.generate(collation)).to eq(
        %(CREATE COLLATION "ruled" (PROVIDER = icu, LOCALE = 'und', RULES = '& a < ''-'' < b');)
      )
    end

    it 'adds the comment, qualified so that it never lands on a built-in collation, unless comments are excluded' do
      collation = case_insensitive.merge(comment: "it's citext")
      create = %(CREATE COLLATION "case_insensitive" (PROVIDER = icu, LOCALE = 'und-u-ks-level2', DETERMINISTIC = false);)

      expect(generator.generate(collation)).to eq(%(#{create}\nCOMMENT ON COLLATION "public"."case_insensitive" IS 'it''s citext';))
      config.include_comments = false
      expect(generator.generate(collation)).to eq(create)
    end
  end
end
