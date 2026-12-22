# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::PolicyGenerator do
  include_context 'with a generator'

  def table(**overrides)
    { schema: 'public', table: 'documents', enabled: true, forced: false, policies: [] }.merge(overrides)
  end

  def policy(**overrides)
    { name: 'tenant', permissive: true, command: 'ALL', roles: ['public'], using: nil, check: nil, comment: nil }.merge(overrides)
  end

  describe '#generate' do
    it 'enables row level security before the policies, leaving defaults out' do
      expect(generator.generate(table(policies: [policy(using: '(tenant_id = 1)')]))).to eq(<<~SQL.strip)
        ALTER TABLE "public"."documents" ENABLE ROW LEVEL SECURITY;
        CREATE POLICY "tenant" ON "public"."documents"
          USING ((tenant_id = 1));
      SQL
    end

    it 'writes every clause that is not the default' do
      restrictive = policy(name: 'office', permissive: false, command: 'UPDATE', roles: %w[app_admin app_user],
                           using: '(tenant_id = 1)', check: 'is_open(state)')

      expect(generator.generate(table(forced: true, policies: [restrictive]))).to eq(<<~SQL.strip)
        ALTER TABLE "public"."documents" ENABLE ROW LEVEL SECURITY;
        ALTER TABLE "public"."documents" FORCE ROW LEVEL SECURITY;
        CREATE POLICY "office" ON "public"."documents" AS RESTRICTIVE FOR UPDATE TO "app_admin", "app_user"
          USING ((tenant_id = 1))
          WITH CHECK (is_open(state));
      SQL
    end

    it 'keeps a table without policies closed' do
      expect(generator.generate(table)).to eq('ALTER TABLE "public"."documents" ENABLE ROW LEVEL SECURITY;')
    end

    it 'does not enable row level security for a table that only has dormant policies' do
      expect(generator.generate(table(enabled: false, policies: [policy]))).to eq('CREATE POLICY "tenant" ON "public"."documents";')
    end

    it 'keeps FORCE on a table whose row level security is disabled' do
      expect(generator.generate(table(enabled: false, forced: true))).to eq('ALTER TABLE "public"."documents" FORCE ROW LEVEL SECURITY;')
    end

    it 'quotes a role named like a keyword, so it never means the loading user' do
      expect(generator.generate(table(enabled: false, policies: [policy(roles: ['current_user', 'odd"role'])])))
        .to eq('CREATE POLICY "tenant" ON "public"."documents" TO "current_user", "odd""role";')
    end

    it 'writes the comment with the policy and quotes every name' do
      odd = policy(name: 'it"s', comment: "Tenant's rows")

      expect(generator.generate(table(schema: 'odd"schema', table: 'odd"table', enabled: false, policies: [odd]))).to eq(<<~SQL.strip)
        CREATE POLICY "it""s" ON "odd""schema"."odd""table";
        COMMENT ON POLICY "it""s" ON "odd""schema"."odd""table" IS 'Tenant''s rows';
      SQL
    end

    it 'leaves the comment out when comments are not dumped' do
      config.include_comments = false

      expect(generator.generate(table(enabled: false, policies: [policy(comment: 'x')]))).to eq('CREATE POLICY "tenant" ON "public"."documents";')
    end
  end
end
