# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../lib/better_structure_sql/adapters/postgresql_adapter'

# Runs on a real server: what matters is how PostgreSQL stores and deparses a rule.
RSpec.describe BetterStructureSql::Adapters::Postgresql::Rules do
  let(:connection) { ActiveRecord::Base.connection }
  let(:adapter)    { BetterStructureSql::Adapters::PostgresqlAdapter.new(connection) }

  before do
    skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i)

    connection.execute(<<~SQL)
      CREATE TABLE rules_docs (id integer, status varchar(20));
      CREATE VIEW rules_view AS SELECT id FROM rules_docs;
    SQL
  end

  def fetch
    adapter.fetch_rules(connection)
  end

  it 'returns the rules of tables, partitions and views, but not the one that implements a view' do
    connection.execute(<<~SQL)
      CREATE TABLE rules_events (id integer, kind text) PARTITION BY LIST (kind);
      CREATE TABLE rules_events_a PARTITION OF rules_events FOR VALUES IN ('a');
      CREATE RULE keep AS ON DELETE TO rules_events_a DO INSTEAD NOTHING;
      CREATE RULE keep AS ON DELETE TO rules_events DO INSTEAD NOTHING;
      CREATE RULE "Keep" AS ON DELETE TO rules_view DO INSTEAD NOTHING;
      CREATE RULE add AS ON INSERT TO rules_view DO INSTEAD INSERT INTO rules_docs (id) VALUES (NEW.id);
      ALTER TABLE rules_events ENABLE ALWAYS RULE keep;
      COMMENT ON RULE keep ON rules_events IS 'History';
    SQL

    expect(fetch).to eq(
      [
        { schema: 'public', table: 'rules_events', name: 'keep', enabled: 'A', comment: 'History',
          definition: "CREATE RULE keep AS\n    ON DELETE TO public.rules_events DO INSTEAD NOTHING;" },
        { schema: 'public', table: 'rules_events_a', name: 'keep', enabled: 'O', comment: nil,
          definition: "CREATE RULE keep AS\n    ON DELETE TO public.rules_events_a DO INSTEAD NOTHING;" },
        { schema: 'public', table: 'rules_view', name: 'Keep', enabled: 'O', comment: nil,
          definition: "CREATE RULE \"Keep\" AS\n    ON DELETE TO public.rules_view DO INSTEAD NOTHING;" },
        { schema: 'public', table: 'rules_view', name: 'add', enabled: 'O', comment: nil,
          definition: "CREATE RULE add AS\n    ON INSERT TO public.rules_view DO INSTEAD  INSERT INTO rules_docs (id)\n  VALUES (new.id);" }
      ]
    )
  end

  it 'skips the rules of a relation owned by an extension: CREATE EXTENSION creates them' do
    connection.execute(<<~SQL)
      CREATE EXTENSION IF NOT EXISTS pgcrypto;
      CREATE RULE keep AS ON DELETE TO rules_view DO INSTEAD NOTHING;
      ALTER EXTENSION pgcrypto ADD VIEW rules_view;
    SQL

    expect(fetch).to eq([])
  end

  it 'returns the definition in the spelling that survives a reload' do
    connection.execute(<<~SQL)
      CREATE RULE listed AS ON DELETE TO rules_docs WHERE OLD.status IN ('open', 'new') DO INSTEAD NOTHING
    SQL
    rule = fetch.first
    connection.execute('DROP RULE listed ON rules_docs')
    connection.execute(rule[:definition])

    expect(rule[:definition]).to eq(<<~SQL.strip)
      CREATE RULE listed AS
          ON DELETE TO public.rules_docs
         WHERE ((old.status)::text = ANY (ARRAY[('open'::character varying)::text, ('new'::character varying)::text])) DO INSTEAD NOTHING;
    SQL
    expect(fetch).to eq([rule])
  end
end
