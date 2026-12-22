# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../lib/better_structure_sql/adapters/postgresql_adapter'
require_relative '../../support/query_log'

# Runs on a real server: what matters is how PostgreSQL stores and deparses a policy.
# DatabaseCleaner rolls every example back, roles included.
RSpec.describe BetterStructureSql::Adapters::Postgresql::Policies do
  let(:connection) { ActiveRecord::Base.connection }
  let(:adapter)    { BetterStructureSql::Adapters::PostgresqlAdapter.new(connection) }

  before do
    skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i)

    connection.execute(<<~SQL)
      CREATE TABLE policies_docs (id integer, tenant_id integer, status varchar(20));
      CREATE TABLE policies_plain (id integer);
    SQL
  end

  def fetch
    adapter.fetch_policies(connection)
  end

  def fetch_policy(name)
    fetch.flat_map { |table| table[:policies] }.find { |policy| policy[:name] == name }
  end

  def generate(table)
    BetterStructureSql::Generators::PolicyGenerator.new(BetterStructureSql::Configuration.new, adapter).generate(table)
  end

  it 'returns the policies of a table sorted by name, and no table without row level security' do
    connection.execute(<<~SQL)
      ALTER TABLE policies_docs ENABLE ROW LEVEL SECURITY;
      CREATE POLICY tenant ON policies_docs USING (tenant_id = 1);
      CREATE POLICY "Insert" ON policies_docs AS RESTRICTIVE FOR INSERT TO pg_read_all_data, pg_monitor WITH CHECK (id > 0);
      COMMENT ON POLICY tenant ON policies_docs IS 'Own rows';
    SQL

    expect(fetch).to eq(
      [
        {
          schema: 'public', table: 'policies_docs', enabled: true, forced: false,
          policies: [
            { name: 'Insert', permissive: false, command: 'INSERT', roles: %w[pg_monitor pg_read_all_data],
              using: nil, check: '(id > 0)', comment: nil },
            { name: 'tenant', permissive: true, command: 'ALL', roles: ['public'],
              using: '(tenant_id = 1)', check: nil, comment: 'Own rows' }
          ]
        }
      ]
    )
  end

  it 'returns tables that are enabled without a policy, only forced, or only have dormant policies' do
    connection.execute(<<~SQL)
      CREATE TABLE policies_closed (id integer);
      ALTER TABLE policies_closed ENABLE ROW LEVEL SECURITY;
      ALTER TABLE policies_plain FORCE ROW LEVEL SECURITY;
      CREATE POLICY dormant ON policies_docs FOR SELECT;
    SQL

    expect(fetch.map { |table| [table[:table], table[:enabled], table[:forced], table[:policies].pluck(:name)] })
      .to eq([['policies_closed', true, false, []], ['policies_docs', false, false, ['dormant']], ['policies_plain', false, true, []]])
  end

  it 'reports a partition and its parent separately: neither setting nor policies are inherited' do
    connection.execute(<<~SQL)
      CREATE TABLE policies_events (id integer, kind text) PARTITION BY LIST (kind);
      CREATE TABLE policies_events_a PARTITION OF policies_events FOR VALUES IN ('a');
      CREATE TABLE policies_events_b PARTITION OF policies_events FOR VALUES IN ('b');
      ALTER TABLE policies_events ENABLE ROW LEVEL SECURITY;
      ALTER TABLE policies_events_b ENABLE ROW LEVEL SECURITY;
      CREATE POLICY on_parent ON policies_events USING (true);
      CREATE POLICY on_partition ON policies_events_b USING (false);
    SQL

    expect(fetch.map { |table| [table[:table], table[:policies].pluck(:name)] })
      .to eq([['policies_events', ['on_parent']], ['policies_events_b', ['on_partition']]])
  end

  it 'covers a table owned by an extension: CREATE EXTENSION does not bring its row filtering back' do
    connection.execute(<<~SQL)
      CREATE EXTENSION IF NOT EXISTS pgcrypto;
      ALTER EXTENSION pgcrypto ADD TABLE policies_docs;
      ALTER TABLE policies_docs ENABLE ROW LEVEL SECURITY;
    SQL

    expect(fetch.pluck(:table)).to eq(['policies_docs'])
  end

  it 'reads all tables and policies with one query' do
    connection.execute('CREATE POLICY a ON policies_docs; CREATE POLICY b ON policies_docs; CREATE POLICY c ON policies_plain;')
    adapter

    expect(QueryLog.record(connection) { fetch }.size).to eq(1)
  end

  describe 'roles' do
    it 'names the role CURRENT_USER stood for when the policy was created' do
      connection.execute('CREATE POLICY mine ON policies_docs TO CURRENT_USER')

      expect(fetch_policy('mine')[:roles]).to eq([connection.select_value('SELECT current_user')])
    end

    it 'keeps a role named like a keyword apart from the keyword' do
      connection.execute('CREATE ROLE "session_user"; CREATE POLICY keyword ON policies_docs TO "session_user", "session_user"')
      table = fetch.first
      connection.execute('DROP POLICY keyword ON policies_docs')
      connection.execute(generate(table))

      expect(fetch).to eq([table])
      expect(fetch_policy('keyword')[:roles]).to eq(['session_user'])
    end

    it 'fails to load where a role is missing and leaves nothing half open' do
      connection.execute(<<~SQL)
        CREATE ROLE bss_policies_absent;
        ALTER TABLE policies_docs ENABLE ROW LEVEL SECURITY;
        CREATE POLICY absent ON policies_docs TO bss_policies_absent USING (tenant_id = 1);
      SQL
      sql = generate(fetch.first)
      connection.execute(<<~SQL)
        DROP POLICY absent ON policies_docs;
        ALTER TABLE policies_docs DISABLE ROW LEVEL SECURITY;
        DROP ROLE bss_policies_absent;
      SQL

      expect { connection.transaction(requires_new: true) { connection.execute(sql) } }
        .to raise_error(ActiveRecord::StatementInvalid, /role "bss_policies_absent" does not exist/)
      expect(fetch).to eq([])
    end
  end

  # PostgreSQL prints both conditions differently once its own output was loaded
  it 'returns expressions in the spelling that survives a reload' do
    connection.execute(<<~SQL)
      CREATE POLICY listed ON policies_docs
        USING (id BETWEEN 1 AND 9 AND tenant_id = 1)
        WITH CHECK (tenant_id = 1 AND status IN ('open', 'it''s, (new)'));
    SQL
    table = fetch.first
    connection.execute('DROP POLICY listed ON policies_docs')
    connection.execute(generate(table))

    expect(table[:policies].first).to include(
      using: '((id >= 1) AND (id <= 9) AND (tenant_id = 1))',
      check: "((tenant_id = 1) AND ((status)::text = ANY (ARRAY[('open'::character varying)::text, " \
             "('it''s, (new)'::character varying)::text])))"
    )
    expect(fetch).to eq([table])
  end
end
