# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::TextSearchGenerator do
  include_context 'with a generator'

  let(:dictionary) do
    { type: 'dictionary', schema: 'public', name: 'plain', template: %w[pg_catalog simple], options: nil, comment: nil }
  end
  let(:configuration) do
    { type: 'configuration', schema: 'public', name: 'french', parser: %w[pg_catalog default], mappings: [], comment: nil }
  end

  describe '#generate' do
    it 'creates a dictionary without options' do
      expect(generator.generate(dictionary)).to eq(
        'CREATE TEXT SEARCH DICTIONARY "public"."plain" (TEMPLATE = "pg_catalog"."simple");'
      )
    end

    it 'keeps the options and the comment of a dictionary' do
      dictionary.merge!(name: 'No "accents"', template: %w[extensions unaccent],
                        options: "rules = 'unaccent'", comment: "It's accent-free")

      expect(generator.generate(dictionary)).to eq(<<~SQL.strip)
        CREATE TEXT SEARCH DICTIONARY "public"."No ""accents""" (TEMPLATE = "extensions"."unaccent", rules = 'unaccent');
        COMMENT ON TEXT SEARCH DICTIONARY "public"."No ""accents""" IS 'It''s accent-free';
      SQL
    end

    it 'creates a configuration without mappings' do
      expect(generator.generate(configuration)).to eq(
        'CREATE TEXT SEARCH CONFIGURATION "public"."french" (PARSER = "pg_catalog"."default");'
      )
    end

    it 'maps the token types of a configuration, one statement per dictionary list' do
      configuration.merge!(
        mappings: [
          { tokens: %w[asciiword asciihword], dictionaries: [%w[pg_catalog french_stem]] },
          { tokens: %w[word int], dictionaries: [%w[public unaccent], %w[pg_catalog french_stem]] }
        ],
        comment: 'French without accents'
      )

      expect(generator.generate(configuration)).to eq(<<~SQL.strip)
        CREATE TEXT SEARCH CONFIGURATION "public"."french" (PARSER = "pg_catalog"."default");
        ALTER TEXT SEARCH CONFIGURATION "public"."french"
          ADD MAPPING FOR "asciiword", "asciihword"
          WITH "pg_catalog"."french_stem";
        ALTER TEXT SEARCH CONFIGURATION "public"."french"
          ADD MAPPING FOR "word", "int"
          WITH "public"."unaccent", "pg_catalog"."french_stem";
        COMMENT ON TEXT SEARCH CONFIGURATION "public"."french" IS 'French without accents';
      SQL
    end

    it 'leaves comments out when the dump has none' do
      config.include_comments = false
      dictionary[:comment] = 'internal'

      expect(generator.generate(dictionary)).to eq(
        'CREATE TEXT SEARCH DICTIONARY "public"."plain" (TEMPLATE = "pg_catalog"."simple");'
      )
    end
  end
end
