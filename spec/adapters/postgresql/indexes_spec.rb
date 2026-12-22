# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../lib/better_structure_sql/adapters/postgresql_adapter'

RSpec.describe BetterStructureSql::Adapters::Postgresql::Indexes do
  let(:connection) { ActiveRecord::Base.connection }
  let(:adapter)    { BetterStructureSql::Adapters::PostgresqlAdapter.new(connection) }
  let(:generator)  { BetterStructureSql::Generators::IndexGenerator.new(BetterStructureSql::Configuration.new, adapter) }
  let(:indexes)    { adapter.fetch_indexes(connection).select { |index| index[:table].start_with?('visits') } }
  let(:statements) { indexes.map { |index| generator.generate(index) } }

  before do
    skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i)

    connection.execute(<<~SQL)
      CREATE TABLE visits (id int NOT NULL, page text, seen_on date NOT NULL) PARTITION BY RANGE (seen_on);
      CREATE TABLE visits_2023 PARTITION OF visits FOR VALUES FROM ('2023-01-01') TO ('2024-01-01');
      CREATE TABLE visits_2024 PARTITION OF visits FOR VALUES FROM ('2024-01-01') TO ('2025-01-01');
    SQL
  end

  it 'creates the indexes of all partitions with one statement' do
    connection.execute('CREATE INDEX visits_page ON visits (page, lower(page)) WITH (fillfactor = 80)')

    expect(statements).to eq([
      "CREATE INDEX visits_page ON public.visits USING btree (page, lower(page)) WITH (fillfactor='80');"
    ])
  end

  it 'only removes the ONLY that belongs to the statement' do
    connection.execute(%q(CREATE INDEX "a "" ON ONLY b" ON visits (page) WHERE page <> ' ON ONLY '))

    expect(statements).to eq([
      %q(CREATE INDEX "a "" ON ONLY b" ON public.visits USING btree (page) WHERE (page <> ' ON ONLY '::text);)
    ])
  end

  it 'attaches the indexes of the partitions one by one when one has another name' do
    connection.execute(<<~SQL)
      CREATE INDEX visits_page ON visits (page);
      ALTER INDEX visits_2023_page_idx RENAME TO visits_old_page;
    SQL

    expect(statements).to eq([<<~SQL.chomp])
      CREATE INDEX visits_page ON ONLY public.visits USING btree (page);
      CREATE INDEX visits_old_page ON public.visits_2023 USING btree (page);
      ALTER INDEX "visits_page" ATTACH PARTITION "visits_old_page";
      CREATE INDEX visits_2024_page_idx ON public.visits_2024 USING btree (page);
      ALTER INDEX "visits_page" ATTACH PARTITION "visits_2024_page_idx";
    SQL
  end

  it 'attaches the indexes one by one when they are named after a column that was renamed since' do
    connection.execute(<<~SQL)
      DROP TABLE visits_2024;
      CREATE INDEX visits_cast ON visits ((page::varchar));
      ALTER TABLE visits RENAME COLUMN page TO path;
    SQL

    expect(statements).to eq([<<~SQL.chomp])
      CREATE INDEX visits_cast ON ONLY public.visits USING btree (((path)::character varying));
      CREATE INDEX visits_2023_page_idx ON public.visits_2023 USING btree (((path)::character varying));
      ALTER INDEX "visits_cast" ATTACH PARTITION "visits_2023_page_idx";
    SQL
  end

  it 'does not take a renamed column for the one an index is named after because both names start the same' do
    connection.execute(<<~SQL)
      DROP TABLE visits_2024;
      CREATE INDEX visits_cast ON visits ((page::varchar), lower(page));
      ALTER TABLE visits RENAME COLUMN page TO page2;
    SQL

    expect(statements).to eq([<<~SQL.chomp])
      CREATE INDEX visits_cast ON ONLY public.visits USING btree (((page2)::character varying), lower(page2));
      CREATE INDEX visits_2023_page_lower_idx ON public.visits_2023 USING btree (((page2)::character varying), lower(page2));
      ALTER INDEX "visits_cast" ATTACH PARTITION "visits_2023_page_lower_idx";
    SQL
  end

  it 'does not take a word of a longer column name for the old name' do
    connection.execute('DROP TABLE visits_2024; CREATE INDEX visits_cast ON visits ((page::varchar)); ALTER TABLE visits RENAME COLUMN page TO "path page"')
    expect(statements.first).to include('CREATE INDEX visits_2023_page_idx ON public.visits_2023')
  end

  it 'does not take a name with other capitals for the old name' do
    connection.execute('DROP TABLE visits_2024; CREATE INDEX visits_cast ON visits ((page::varchar)); ALTER TABLE visits RENAME COLUMN page TO "Page"')

    expect(statements.first).to include('CREATE INDEX visits_2023_page_idx ON public.visits_2023')
  end

  it 'recognizes names that end in a number, or got one because the index has the name already' do
    connection.execute(<<~SQL)
      ALTER TABLE visits RENAME COLUMN page TO page2;
      CREATE INDEX visits_numbers ON visits ((page2::varchar), (page2::varchar(3)), lower(page2), lower(page2 || 'x'), md5(page2));
    SQL

    expect(connection.select_values("SELECT relname FROM pg_class WHERE relname LIKE 'visits\\_202%idx'")).to all(end_with('_page2_page21_lower_lower1_md5_idx'))
    expect(statements).to contain_exactly(start_with('CREATE INDEX visits_numbers ON public.visits USING btree (').and(end_with(');')))
    expect(statements.first.lines.size).to eq(1)
  end

  it 'recognizes the generated names of expressions' do
    connection.execute(<<~SQL)
      CREATE INDEX visits_all ON visits
        ((page::varchar), lower(page), upper(page), (page || 'x'), (page || 'y'), (seen_on::timestamp AT TIME ZONE 'UTC'), coalesce(page, ''));
    SQL

    expect(connection.select_values("SELECT relname FROM pg_class WHERE relname LIKE 'visits\\_202%idx'")).to all(end_with('_page_lower_upper_expr_expr1_timezone_coalesce_idx'))
    expect(statements).to contain_exactly(start_with('CREATE INDEX visits_all ON public.visits USING btree (').and(end_with(');')))
    expect(statements.first.lines.size).to eq(1)
  end

  it 'leaves a partitioned index incomplete when a partition has none' do
    connection.execute(<<~SQL)
      CREATE INDEX visits_page ON ONLY visits (page);
      CREATE INDEX visits_2023_page ON visits_2023 (page);
      ALTER INDEX visits_page ATTACH PARTITION visits_2023_page;
    SQL

    expect(statements).to eq([<<~SQL.chomp])
      CREATE INDEX visits_page ON ONLY public.visits USING btree (page);
      CREATE INDEX visits_2023_page ON public.visits_2023 USING btree (page);
      ALTER INDEX "visits_page" ATTACH PARTITION "visits_2023_page";
    SQL
  end

  # PostgreSQL only marks such an index valid when the next partition index is attached
  it 'ignores that an index is still marked invalid when no partition lacks it' do
    connection.execute(<<~SQL)
      CREATE INDEX visits_page ON ONLY visits (page);
      ALTER TABLE visits DETACH PARTITION visits_2023;
      ALTER TABLE visits DETACH PARTITION visits_2024;
      CREATE TABLE visits_by_id (id int, page text) PARTITION BY RANGE (id);
      CREATE TABLE visits_by_id_low PARTITION OF visits_by_id FOR VALUES FROM (0) TO (10);
      CREATE INDEX visits_by_id_page ON visits_by_id (page);
      UPDATE pg_index SET indisvalid = false WHERE indexrelid = 'visits_by_id_page'::regclass;
    SQL

    expect(connection.select_values("SELECT DISTINCT indisvalid FROM pg_index WHERE indexrelid IN ('visits_page'::regclass, 'visits_by_id_page'::regclass)")).to eq([false])
    expect(statements).to eq([
      'CREATE INDEX visits_page ON public.visits USING btree (page);',
      'CREATE INDEX visits_by_id_page ON public.visits_by_id USING btree (page);'
    ])
  end

  it 'attaches the indexes one by one when a partition has a matching index of its own' do
    connection.execute(<<~SQL)
      DROP TABLE visits_2024;
      CREATE INDEX visits_page ON visits (page);
      CREATE INDEX visits_own ON visits_2023 (page DESC);
    SQL

    expect(statements).to eq([<<~SQL.chomp, 'CREATE INDEX visits_own ON public.visits_2023 USING btree (page DESC);'])
      CREATE INDEX visits_page ON ONLY public.visits USING btree (page);
      CREATE INDEX visits_2023_page_idx ON public.visits_2023 USING btree (page);
      ALTER INDEX "visits_page" ATTACH PARTITION "visits_2023_page_idx";
    SQL
  end

  it 'attaches the index of a constraint without creating it' do
    connection.execute(<<~SQL)
      ALTER TABLE visits_2023 ADD CONSTRAINT visits_2023_own UNIQUE (id, seen_on);
      CREATE UNIQUE INDEX visits_unique ON visits (id, seen_on);
      ALTER INDEX visits_2024_id_seen_on_idx RENAME TO visits_2024_unique;
    SQL

    expect(statements).to eq([<<~SQL.chomp])
      CREATE UNIQUE INDEX visits_unique ON ONLY public.visits USING btree (id, seen_on);
      ALTER INDEX "visits_unique" ATTACH PARTITION "visits_2023_own";
      CREATE UNIQUE INDEX visits_2024_unique ON public.visits_2024 USING btree (id, seen_on);
      ALTER INDEX "visits_unique" ATTACH PARTITION "visits_2024_unique";
    SQL
  end

  it 'prints a predicate the way it is printed after a reload' do
    connection.execute("CREATE INDEX visits_kinds ON visits_2023 (id) WHERE page::varchar IN ('a', 'b')")
    first = statements

    connection.execute("DROP INDEX visits_kinds; #{first.join}")

    expect(first).to eq([
      'CREATE INDEX visits_kinds ON public.visits_2023 USING btree (id) WHERE (((page)::character varying)::text = ' \
      "ANY (ARRAY[('a'::character varying)::text, ('b'::character varying)::text]));"
    ])
    expect(adapter.fetch_indexes(connection).pluck(:definition).map { |definition| "#{definition};" }).to include(*first)
  end

  it 'returns the statistics targets of expressions' do
    connection.execute(<<~SQL)
      CREATE INDEX visits_expressions ON visits_2023 (id, lower(page), upper(page));
      ALTER INDEX visits_expressions ALTER COLUMN 3 SET STATISTICS 250;
    SQL

    expect(indexes).to eq([
      { schema: 'public', table: 'visits_2023', name: 'visits_expressions', clustered: false, statistics_targets: { '3' => 250 },
        definition: 'CREATE INDEX visits_expressions ON public.visits_2023 USING btree (id, lower(page), upper(page))' }
    ])
  end

  it 'skips the invalid index a failed CREATE INDEX CONCURRENTLY leaves behind' do
    connection.execute(<<~SQL)
      CREATE INDEX visits_failed ON visits_2023 (page);
      UPDATE pg_index SET indisvalid = false WHERE indexrelid = 'visits_failed'::regclass;
    SQL

    expect(indexes).to be_empty
  end
end
