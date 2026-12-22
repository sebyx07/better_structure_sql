# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::ViewGenerator do
  include_context 'with a generator'

  describe '#generate' do
    context 'when view is in public schema' do
      it 'generates CREATE VIEW statement' do
        view = {
          name: 'active_users',
          schema: 'public',
          definition: 'SELECT * FROM users WHERE active = true'
        }
        result = generator.generate(view)

        expect(result).to eq("CREATE OR REPLACE VIEW \"active_users\" AS\nSELECT * FROM users WHERE active = true;")
      end
    end

    context 'when view is in custom schema' do
      it 'generates CREATE VIEW with schema prefix' do
        view = {
          name: 'user_stats',
          schema: 'analytics',
          definition: 'SELECT user_id, COUNT(*) FROM events GROUP BY user_id'
        }
        result = generator.generate(view)

        expect(result).to eq("CREATE OR REPLACE VIEW \"analytics\".\"user_stats\" AS\nSELECT user_id, COUNT(*) FROM events GROUP BY user_id;")
      end
    end

    context 'when the original CREATE VIEW statement is known (SQLite)' do
      it 'replays it instead of CREATE OR REPLACE VIEW, which SQLite rejects' do
        view = { name: 'active users', schema: 'main', definition: 'SELECT id FROM users',
                 sql: 'CREATE VIEW "active users" AS SELECT id FROM users' }

        expect(generator.generate(view)).to eq('CREATE VIEW "active users" AS SELECT id FROM users;')
      end
    end

    context 'when view has options and column defaults (PostgreSQL)' do
      it 'sets the defaults after the view is created' do
        view = { name: 'new_users', schema: 'public', definition: ' SELECT id, name AS "Name" FROM users;',
                 options: 'security_barrier=true, check_option=local',
                 column_defaults: [{ column: 'id', default: '1' }, { column: 'Name', default: "'it''s new'::text" }] }

        expect(generator.generate(view)).to eq(<<~SQL.strip)
          CREATE OR REPLACE VIEW "new_users" WITH (security_barrier=true, check_option=local) AS
          SELECT id, name AS "Name" FROM users;
          ALTER VIEW "new_users" ALTER COLUMN "id" SET DEFAULT 1;
          ALTER VIEW "new_users" ALTER COLUMN "Name" SET DEFAULT 'it''s new'::text;
        SQL
      end
    end

    context 'when an earlier statement creates the view' do
      it 'only sets the defaults' do
        view = { name: 'New users', schema: 'public', exists: true, column_defaults: [{ column: 'id', default: 'next_id()' }] }

        expect(generator.generate(view)).to eq('ALTER VIEW "New users" ALTER COLUMN "id" SET DEFAULT next_id();')
      end
    end

    context 'when definition already has semicolon' do
      it 'does not add duplicate semicolon' do
        view = {
          name: 'simple_view',
          schema: 'public',
          definition: 'SELECT 1;'
        }
        result = generator.generate(view)

        expect(result).to eq("CREATE OR REPLACE VIEW \"simple_view\" AS\nSELECT 1;")
      end
    end
  end
end
