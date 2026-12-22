# frozen_string_literal: true

require 'rails_helper'

RSpec.describe BetterStructureSql::SchemaMap do
  subject(:map) { described_class.new(connection, tables:) }

  let(:connection) { ActiveRecord::Base.connection }
  let(:tables)     { %w[map_users] }

  before do
    connection.create_table(:map_accounts) { |t| t.string :name, null: false }
    connection.create_table(:map_users) do |t|
      t.references :map_account, null: false, foreign_key: true
      t.string :email, null: false, index: { unique: true }
      t.bigint :map_team_id
      t.timestamps
    end
    connection.create_table(:map_teams)
    connection.create_table(:map_unrelated)
  end

  def lines
    map.to_s.lines.map(&:chomp)
  end

  it 'describes each table in one line: keys, nullability, uniqueness and relations' do
    expect(lines).to include(
      a_string_matching(/\A- \*\*map_users\*\*: id\* \w+, map_account_id! -> map_accounts, email!= varchar, map_team_id ~> map_teams, timestamps\z/)
    )
  end

  it 'explains a table with its comment, on one line' do
    skip 'SQLite has no comments' unless connection.supports_comments?

    connection.change_table_comment(:map_users, "People;\nwho log in")

    expect(lines).to include(a_string_starting_with('- **map_users** (People; who log in): id* '))
  end

  it 'shows what the database says as text, not as Markdown or HTML' do
    skip 'Not PostgreSQL' unless connection.adapter_name == 'PostgreSQL'

    connection.execute("CREATE TYPE map_state AS ENUM ('*new*', '<b>done')")
    connection.change_table_comment(:map_users, 'See `x`, <!-- [y](z) \\')
    connection.add_column(:map_users, :tags, :string, array: true)

    expect(lines).to include(
      a_string_starting_with('- **map_users** (See \`x\`, \<!-- \[y](z) \\\\): ').and(a_string_including(' tags varchar[], ')), '- **map_state**: \*new\*, \<b>done'
    )
  end

  it 'marks the column of a unique index as unique, not one that is only included or in its condition' do
    skip 'Not PostgreSQL' unless connection.adapter_name == 'PostgreSQL'

    connection.execute(<<~SQL)
      CREATE TABLE map_codes (id bigint PRIMARY KEY, code text, label text, active boolean, slug text);
      CREATE UNIQUE INDEX map_codes_1 ON map_codes (code) INCLUDE (label);
      CREATE UNIQUE INDEX map_codes_2 ON map_codes (slug) WHERE coalesce(active);
    SQL

    expect(described_class.new(connection, tables: %w[map_codes]).to_s)
      .to include("- **map_codes**: id* bigint, code= text, label text, active boolean, slug text\n")
  end

  it 'marks the column of a unique index as unique, however the index sorts it' do
    connection.add_index(:map_users, :map_team_id, unique: true, order: { map_team_id: :desc })

    expect(lines).to include(a_string_including('map_team_id= ~> map_teams'), '  "map_teams" |o..o| "map_users" : "map_team_id"')
  end

  it 'takes the columns of a unique index from its list, not from its name' do
    connection.execute('CREATE UNIQUE INDEX "by (map_team_id)" ON map_users (id)')

    expect(lines).to include(a_string_including('map_team_id ~> map_teams'))
  end

  describe 'foreign keys of several columns' do
    let(:tables) { %w[map_orders] }

    before do
      connection.execute('CREATE TABLE map_billing_accounts (tenant_id integer NOT NULL, id integer NOT NULL, PRIMARY KEY (tenant_id, id))')
      connection.execute(<<~SQL)
        CREATE TABLE map_orders (
          id integer PRIMARY KEY, map_account_id integer NOT NULL, tenant_id integer NOT NULL, map_team_id integer,
          FOREIGN KEY (tenant_id, map_account_id) REFERENCES map_billing_accounts (tenant_id, id)
        )
      SQL
    end

    it 'are one relation, and no name of their columns is taken for another' do
      expect(lines).to include(a_string_ending_with('(tenant_id, map_account_id) -> map_billing_accounts'), '  "map_billing_accounts" ||--o{ "map_orders" : "tenant_id, map_account_id"')
      expect(lines.grep(/map_orders/)).to include(a_string_matching(/map_account_id! int\w*, tenant_id! int\w*, map_team_id ~> map_teams, \(/i))
      expect(lines.grep(/"map_accounts"/)).to eq([])
    end

    it 'are all there when two of them have the same columns' do
      connection.execute('CREATE TABLE map_ledgers (tenant_id integer NOT NULL, id integer NOT NULL, PRIMARY KEY (tenant_id, id))')
      connection.execute(<<~SQL)
        CREATE TABLE map_entries (
          id integer PRIMARY KEY, tenant_id integer NOT NULL, part_id integer NOT NULL, owner_id bigint,
          FOREIGN KEY (tenant_id, part_id) REFERENCES map_billing_accounts (tenant_id, id), FOREIGN KEY (tenant_id, part_id) REFERENCES map_ledgers (tenant_id, id),
          FOREIGN KEY (owner_id) REFERENCES map_teams (id), FOREIGN KEY (owner_id) REFERENCES map_accounts (id)
        )
      SQL
      lines = described_class.new(connection, tables: %w[map_entries]).to_s.lines.map(&:chomp)

      expect(lines).to include('  "map_billing_accounts" ||--o{ "map_entries" : "tenant_id, part_id"', '  "map_ledgers" ||--o{ "map_entries" : "tenant_id, part_id"',
                               a_string_matching(/owner_id -> (map_teams and map_accounts|map_accounts and map_teams), /))
    end

    it 'are unique when some of their columns are' do
      connection.add_index(:map_orders, %i[map_account_id tenant_id], unique: true)

      expect(lines).to include('  "map_billing_accounts" ||--o| "map_orders" : "tenant_id, map_account_id"')
    end
  end

  it 'reads any name in a foreign key' do
    skip 'Not PostgreSQL' unless connection.adapter_name == 'PostgreSQL'

    connection.execute(<<~SQL)
      CREATE TABLE "map ""odd"", (one)" (id integer PRIMARY KEY);
      CREATE TABLE map_lines ("a, b\n) c" integer REFERENCES "map ""odd"", (one)" (id));
    SQL

    expect(described_class.new(connection, tables: %w[map_lines]).to_s).to include('- **map_lines**: a, b ) c -> map "odd", (one)')
  end

  it 'draws the relations, dotted when only the column name says so' do
    expect(lines).to include('erDiagram', '  "map_accounts" ||--o{ "map_users" : "map_account_id"', '  "map_teams" |o..o{ "map_users" : "map_team_id"')
  end

  it 'shows the chosen tables with their neighbours only' do
    expect(lines.grep(/\A- \*\*/).map { |line| line[/\*\*(.+?)\*\*/, 1] }).to eq(%w[map_accounts map_teams map_users])
  end

  it 'is the same on every run' do
    expect(map.to_s).to eq(described_class.new(connection, tables:).to_s)
  end

  it 'names a table that does not exist' do
    expect { described_class.new(connection, tables: %w[map_users nope]) }.to raise_error(BetterStructureSql::Error, 'Unknown table: nope')
  end

  it 'suggests where to start instead of drawing a diagram nobody can read' do
    stub_const("#{described_class}::MAX_DIAGRAM_RELATIONS", 1)

    expect(lines.last).to match(/2 relations are too many for one diagram\. Draw a part: rails db:schema:map TABLES=map_\w+/)
  end
end
