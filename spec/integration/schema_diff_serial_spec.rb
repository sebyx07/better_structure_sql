# frozen_string_literal: true

require 'rails_helper'
require 'support/postgresql_catalog'

# The server judges what a serial column stands for: names, defaults and options of its sequence
RSpec.describe BetterStructureSql::SchemaDiff::SerialColumns do
  let(:connection) { ActiveRecord::Base.connection }

  before { skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i) }

  # The schema of the suite comes back with the rollback of the example
  def catalog_after(statements)
    connection.execute('DROP SCHEMA public CASCADE; CREATE SCHEMA public')
    statements.each { |sql| connection.execute(sql) }
    PostgresqlCatalog.fingerprint(connection)
  end

  names = ['users', 'Odd "Name"', "it's", 'ünïcode', 'a.b', '1st', 'order', 'x$y', 'l' * 40, 'é' * 25, 'n' * 63]
  names.product(names).each_slice(names.size) do |pairs|
    it "spells out the sequence the server creates for a column of #{pairs.first.first}" do
      tables = pairs.map.with_index do |(table, column), index|
        table, column = [table, column].map { |name| connection.quote_column_name(name) }
        "CREATE TABLE IF NOT EXISTS #{table} (\n  #{column} #{described_class::TYPES.keys[index % 3]}\n);"
      end

      tables.each do |sql|
        spelled_out = described_class.spell_out([sql]) { { unlogged: false } }

        expect(spelled_out.size).to eq(3)
        expect(catalog_after(spelled_out.values_at(1, 0, 2))).to eq(catalog_after([sql]))
      end
    end
  end

  it 'spells out several columns, a named NOT NULL and an unlogged table' do
    sql = "CREATE UNLOGGED TABLE IF NOT EXISTS \"t\" (\n  \"a\" bigserial,\n  \"b\" serial CONSTRAINT \"must\" NOT NULL,\n  \"c\" text DEFAULT 'x serial'\n);"
    table, *others = described_class.spell_out([sql]) { { unlogged: true } }

    expect(table).to eq(<<~SQL.chomp)
      CREATE UNLOGGED TABLE IF NOT EXISTS "t" (
        "a" bigint NOT NULL DEFAULT nextval('t_a_seq'::regclass),
        "b" integer CONSTRAINT "must" NOT NULL DEFAULT nextval('t_b_seq'::regclass),
        "c" text DEFAULT 'x serial'
      );
    SQL
    expect(others.map { |statement| statement[/\A[^\n]*?(?= OWNED|\n)/] })
      .to eq(['CREATE UNLOGGED SEQUENCE IF NOT EXISTS "t_a_seq"', 'ALTER SEQUENCE "t_a_seq"', 'CREATE UNLOGGED SEQUENCE IF NOT EXISTS "t_b_seq"', 'ALTER SEQUENCE "t_b_seq"'])
  end
end
