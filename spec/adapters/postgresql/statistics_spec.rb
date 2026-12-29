# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../lib/better_structure_sql/adapters/postgresql_adapter'

RSpec.describe BetterStructureSql::Adapters::Postgresql::Statistics do
  let(:connection) { ActiveRecord::Base.connection }
  let(:adapter)    { BetterStructureSql::Adapters::PostgresqlAdapter.new(connection) }
  let(:statistics) { adapter.fetch_statistics(connection) }

  before do
    skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i)

    connection.execute('CREATE TABLE cities (name varchar, zip text, state text)')
  end

  it 'returns the definition, target and comment' do
    connection.execute(<<~SQL)
      CREATE STATISTICS cities_mcv (mcv) ON state, lower(zip) FROM cities;
      ALTER STATISTICS cities_mcv SET STATISTICS 0;
      COMMENT ON STATISTICS cities_mcv IS 'Correlated';
      CREATE STATISTICS cities_all ON zip, state FROM cities;
    SQL

    expect(statistics).to eq([
      { table: 'cities', name: 'cities_all', definition: 'CREATE STATISTICS public.cities_all ON zip, state FROM cities', target: nil, comment: nil },
      { table: 'cities', name: 'cities_mcv', definition: 'CREATE STATISTICS public.cities_mcv (mcv) ON state, (lower(zip)) FROM cities',
        target: 0, comment: 'Correlated' }
    ])
  end

  it 'reads only types the driver knows, so nothing is printed to stderr' do
    connection.execute('CREATE STATISTICS cities_lower ON zip, (lower(state)) FROM cities')

    expect { statistics }.not_to output.to_stderr
  end

  it 'leaves out statistics of another schema and of materialized views' do
    connection.execute(<<~SQL)
      CREATE SCHEMA elsewhere;
      CREATE STATISTICS elsewhere.cities_other ON zip, state FROM cities;
      CREATE MATERIALIZED VIEW city_names AS SELECT name, zip FROM cities;
      CREATE STATISTICS city_names_all ON name, zip FROM city_names;
    SQL

    expect(statistics).to be_empty
    expect(adapter.send(:fetch_statistics_on, connection, %w[m]).pluck(:name)).to eq(%w[city_names_all])
  end

  it 'prints expressions the way they are printed after a reload' do
    connection.execute(<<~SQL)
      CREATE STATISTICS "cities ON "" x" (mcv) ON zip, (name IN ('it''s, a', 'b')), (length(zip) * (- '1'::integer)) FROM cities;
      CREATE STATISTICS cities_one ON (length(zip) BETWEEN 1 AND 5 AND state = 'x') FROM cities;
    SQL
    first = statements

    connection.execute("DROP STATISTICS \"cities ON \"\" x\", cities_one; #{first.join(';')}")

    expect(first.join("\n")).to eq(<<~SQL.chomp)
      CREATE STATISTICS public."cities ON "" x" (mcv) ON zip, (((name)::text = ANY (ARRAY[('it''s, a'::character varying)::text, ('b'::character varying)::text]))), ((length(zip) * '-1'::integer)) FROM cities
      CREATE STATISTICS public.cities_one ON (((length(zip) >= 1) AND (length(zip) <= 5) AND (state = 'x'::text))) FROM cities
    SQL
    expect(statements).to eq(first)
  end

  it 'lists the columns of an inheritance child by name: a reload can change their order in the table' do
    connection.execute(<<~SQL)
      CREATE TABLE towns () INHERITS (cities);
      ALTER TABLE towns ADD COLUMN "Mayor" text;
      ALTER TABLE cities ADD COLUMN area integer;
      CREATE STATISTICS towns_columns ON zip, "Mayor", area FROM towns;
      CREATE STATISTICS towns_expression ON zip, "Mayor", area, (area * 2) FROM towns;
    SQL

    expect(statements.join("\n")).to eq(<<~SQL.chomp)
      CREATE STATISTICS public.towns_columns ON "Mayor", area, zip FROM towns
      CREATE STATISTICS public.towns_expression ON "Mayor", area, zip, ((area * 2)) FROM towns
    SQL
  end

  def statements
    adapter.fetch_statistics(connection).pluck(:definition)
  end
end
