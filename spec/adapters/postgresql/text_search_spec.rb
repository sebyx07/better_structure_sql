# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../lib/better_structure_sql/adapters/postgresql_adapter'

RSpec.describe BetterStructureSql::Adapters::Postgresql::TextSearch do
  let(:connection) { ActiveRecord::Base.connection }
  let(:objects)    { BetterStructureSql::Adapters::PostgresqlAdapter.new(connection).fetch_text_search_objects(connection) }

  before { skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i) }

  it 'returns dictionaries with their template, options and comment' do
    connection.execute(<<~SQL)
      CREATE TEXT SEARCH DICTIONARY search_plain (TEMPLATE = simple);
      CREATE TEXT SEARCH DICTIONARY search_stem (TEMPLATE = snowball, LANGUAGE = 'english', STOPWORDS = 'english');
      COMMENT ON TEXT SEARCH DICTIONARY search_stem IS 'English stems';
    SQL

    expect(objects).to eq([
      { type: 'dictionary', schema: 'public', name: 'search_plain', template: %w[pg_catalog simple], options: nil, comment: nil },
      { type: 'dictionary', schema: 'public', name: 'search_stem', template: %w[pg_catalog snowball],
        options: "language = 'english', stopwords = 'english'", comment: 'English stems' }
    ])
  end

  it 'returns a thesaurus after the dictionaries it can use' do
    connection.execute(<<~SQL)
      CREATE TEXT SEARCH DICTIONARY search_stem (TEMPLATE = snowball, LANGUAGE = 'english');
      CREATE TEXT SEARCH DICTIONARY a_search_thesaurus (TEMPLATE = thesaurus, DICTFILE = thesaurus_sample, DICTIONARY = search_stem);
    SQL

    expect(objects.pluck(:name)).to eq(%w[search_stem a_search_thesaurus])
  end

  it 'returns configurations after dictionaries, their token types grouped by dictionary list' do
    connection.execute(<<~SQL)
      CREATE TEXT SEARCH DICTIONARY search_plain (TEMPLATE = simple);
      CREATE TEXT SEARCH CONFIGURATION a_search_config (PARSER = "default");
      ALTER TEXT SEARCH CONFIGURATION a_search_config ADD MAPPING FOR hword, email, word WITH search_plain, english_stem;
      ALTER TEXT SEARCH CONFIGURATION a_search_config ADD MAPPING FOR asciiword, int WITH english_stem, search_plain;
      COMMENT ON TEXT SEARCH CONFIGURATION a_search_config IS 'Mixed';
      CREATE TEXT SEARCH CONFIGURATION search_unmapped (PARSER = "default");
    SQL

    expect(objects.pluck(:name)).to eq(%w[search_plain a_search_config search_unmapped])
    expect(objects.last(2)).to eq([
      { type: 'configuration', schema: 'public', name: 'a_search_config', parser: %w[pg_catalog default],
        mappings: [
          { tokens: %w[asciiword int], dictionaries: [%w[pg_catalog english_stem], %w[public search_plain]] },
          { tokens: %w[word email hword], dictionaries: [%w[public search_plain], %w[pg_catalog english_stem]] }
        ],
        comment: 'Mixed' },
      { type: 'configuration', schema: 'public', name: 'search_unmapped', parser: %w[pg_catalog default],
        mappings: [], comment: nil }
    ])
  end

  it 'skips dictionaries and configurations of an extension' do
    connection.execute(<<~SQL)
      CREATE EXTENSION IF NOT EXISTS unaccent;
      CREATE TEXT SEARCH CONFIGURATION search_packaged (COPY = simple);
      ALTER EXTENSION unaccent ADD TEXT SEARCH CONFIGURATION search_packaged;
    SQL

    expect(objects).to eq([])
  end
end
