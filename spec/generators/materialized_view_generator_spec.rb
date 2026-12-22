# frozen_string_literal: true

require 'spec_helper'
require_relative '../support/generator_context'

RSpec.describe BetterStructureSql::Generators::MaterializedViewGenerator do
  include_context 'with a generator'

  describe '#generate' do
    context 'when materialized view has no indexes' do
      it 'generates CREATE MATERIALIZED VIEW statement' do
        matview = {
          name: 'user_stats',
          schema: 'public',
          definition: 'SELECT user_id, COUNT(*) FROM events GROUP BY user_id',
          indexes: []
        }
        result = generator.generate(matview)

        expect(result).to eq("CREATE MATERIALIZED VIEW IF NOT EXISTS \"user_stats\" AS\nSELECT user_id, COUNT(*) FROM events GROUP BY user_id;")
      end
    end

    context 'when materialized view has indexes' do
      it 'generates CREATE MATERIALIZED VIEW with indexes' do
        matview = {
          name: 'user_stats',
          schema: 'public',
          definition: 'SELECT user_id, COUNT(*) FROM events GROUP BY user_id',
          indexes: [
            { name: 'idx_user_stats_user_id', definition: 'CREATE INDEX idx_user_stats_user_id ON user_stats (user_id)' },
            { name: 'idx_user_stats_count', definition: 'CREATE INDEX idx_user_stats_count ON user_stats (count)' }
          ]
        }
        result = generator.generate(matview)

        expected = <<~SQL.strip
          CREATE MATERIALIZED VIEW IF NOT EXISTS "user_stats" AS
          SELECT user_id, COUNT(*) FROM events GROUP BY user_id;

          CREATE INDEX idx_user_stats_user_id ON user_stats (user_id);
          CREATE INDEX idx_user_stats_count ON user_stats (count);
        SQL

        expect(result).to eq(expected)
      end
    end

    context 'when materialized view is in custom schema' do
      it 'generates with schema prefix' do
        matview = {
          name: 'daily_stats',
          schema: 'analytics',
          definition: 'SELECT date, COUNT(*) FROM events GROUP BY date',
          indexes: []
        }
        result = generator.generate(matview)

        expect(result).to eq("CREATE MATERIALIZED VIEW IF NOT EXISTS \"analytics\".\"daily_stats\" AS\nSELECT date, COUNT(*) FROM events GROUP BY date;")
      end
    end

    context 'when materialized view has settings' do
      it 'creates it with its storage, then sets what needs the view or an index to exist' do
        matview = {
          name: 'user_stats',
          schema: 'public',
          access_method: 'columnar',
          storage_parameters: 'fillfactor=70, toast.autovacuum_enabled=false',
          definition: ' SELECT id, label FROM users;',
          column_settings: [
            { column: 'id', statistics: 0, options: "n_distinct='-0.5'" },
            { column: 'The Label', storage: 'EXTERNAL', compression: 'lz4' }
          ],
          indexes: [{ name: 'Idx', definition: 'CREATE UNIQUE INDEX "Idx" ON user_stats (id)' }],
          cluster_index: 'Idx',
          statistics: [{ name: 'stats', definition: 'CREATE STATISTICS public.stats ON id, label FROM user_stats', target: 50 }],
          comment: 'Stats'
        }

        expect(generator.generate(matview)).to eq(<<~SQL.strip)
          CREATE MATERIALIZED VIEW IF NOT EXISTS "user_stats" USING "columnar" WITH (fillfactor=70, toast.autovacuum_enabled=false) AS
          SELECT id, label FROM users;
          ALTER MATERIALIZED VIEW "user_stats" ALTER COLUMN "id" SET STATISTICS 0;
          ALTER MATERIALIZED VIEW "user_stats" ALTER COLUMN "id" SET (n_distinct='-0.5');
          ALTER MATERIALIZED VIEW "user_stats" ALTER COLUMN "The Label" SET STORAGE EXTERNAL;
          ALTER MATERIALIZED VIEW "user_stats" ALTER COLUMN "The Label" SET COMPRESSION lz4;

          CREATE UNIQUE INDEX "Idx" ON user_stats (id);
          ALTER MATERIALIZED VIEW "user_stats" CLUSTER ON "Idx";
          CREATE STATISTICS public.stats ON id, label FROM user_stats;
          ALTER STATISTICS "stats" SET STATISTICS 50;
          COMMENT ON MATERIALIZED VIEW "user_stats" IS 'Stats';
        SQL
      end
    end

    context 'when materialized view has a comment' do
      let(:matview) do
        { name: 'user_stats', schema: 'public', definition: 'SELECT 1', indexes: [], comment: "Per user, it's cached" }
      end

      it 'appends an escaped COMMENT ON MATERIALIZED VIEW' do
        expect(generator.generate(matview)).to eq(<<~SQL.strip)
          CREATE MATERIALIZED VIEW IF NOT EXISTS "user_stats" AS
          SELECT 1;
          COMMENT ON MATERIALIZED VIEW "user_stats" IS 'Per user, it''s cached';
        SQL
      end

      it 'omits the comment when comments are disabled' do
        config.include_comments = false

        expect(generator.generate(matview)).to eq(%(CREATE MATERIALIZED VIEW IF NOT EXISTS "user_stats" AS\nSELECT 1;))
      end
    end
  end
end
