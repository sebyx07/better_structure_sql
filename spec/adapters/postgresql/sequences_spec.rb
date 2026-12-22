# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../lib/better_structure_sql/adapters/postgresql_adapter'

RSpec.describe BetterStructureSql::Adapters::Postgresql::Sequences do
  let(:connection) { ActiveRecord::Base.connection }
  let(:sequences) do
    BetterStructureSql::Adapters::PostgresqlAdapter.new(connection).fetch_sequences(connection)
                                                   .select { |sequence| sequence[:name].start_with?('search_') }
  end

  before { skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i) }

  def supports_unlogged_sequences?
    connection.select_value('SHOW server_version_num').to_i >= 150_000
  end

  it 'returns the definition of a sequence, never its current value' do
    connection.execute('CREATE SEQUENCE search_seq AS integer START WITH 5 INCREMENT BY 2 MINVALUE 3 MAXVALUE 99 CACHE 4 CYCLE')
    connection.execute("SELECT nextval('search_seq'), setval('search_seq', 41)")

    expect(sequences).to eq([
      { name: 'search_seq', schema: 'public', unlogged: false, data_type: 'integer', start_value: 5, increment: 2,
        min_value: 3, max_value: 99, cache_size: 4, cycle: true }
    ])
  end

  it 'returns the limits of a descending sequence' do
    connection.execute('CREATE SEQUENCE search_countdown_seq INCREMENT BY -1')

    expect(sequences).to contain_exactly(
      a_hash_including(start_value: -1, increment: -1, min_value: -9_223_372_036_854_775_808, max_value: -1)
    )
  end

  it 'marks unlogged sequences, including the serial sequence of an unlogged table' do
    skip 'requires PostgreSQL 15' unless supports_unlogged_sequences?
    connection.execute(<<~SQL)
      CREATE UNLOGGED SEQUENCE search_alone_seq;
      CREATE UNLOGGED TABLE search_cache (id serial);
    SQL

    expect(sequences.pluck(:name, :unlogged)).to eq([['search_alone_seq', true], ['search_cache_id_seq', true]])
  end

  it 'skips identity sequences, renamed or not, and sequences of an extension' do
    connection.execute(<<~SQL)
      CREATE TABLE search_people (id bigint GENERATED ALWAYS AS IDENTITY, number bigint GENERATED ALWAYS AS IDENTITY);
      ALTER SEQUENCE search_people_id_seq RENAME TO search_renamed_seq;
      CREATE EXTENSION IF NOT EXISTS unaccent;
      CREATE SEQUENCE search_packaged_seq;
      ALTER EXTENSION unaccent ADD SEQUENCE search_packaged_seq;
    SQL

    expect(sequences).to eq([])
  end
end
