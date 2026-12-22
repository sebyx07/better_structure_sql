# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../lib/better_structure_sql/adapters/postgresql_adapter'

# Runs on a real server: what matters is how PostgreSQL stores and deparses a view.
RSpec.describe BetterStructureSql::Adapters::Postgresql::Views do
  let(:connection) { ActiveRecord::Base.connection }
  let(:adapter)    { BetterStructureSql::Adapters::PostgresqlAdapter.new(connection) }

  before do
    skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i)

    connection.execute('CREATE TABLE views_t (id integer, st varchar(20))')
  end

  describe '#fetch_views' do
    def views
      adapter.fetch_views(connection)
    end

    it 'returns views by name with their options, and column names given as a list' do
      connection.execute(<<~SQL)
        CREATE VIEW views_b (one, "The Status") AS SELECT id, st FROM views_t;
        CREATE VIEW views_a WITH (security_barrier) AS SELECT one FROM views_b WHERE one > 0 WITH LOCAL CHECK OPTION;
      SQL

      expect(views).to eq(
        [
          { schema: 'public', name: 'views_a', definition: " SELECT one\n   FROM views_b\n  WHERE (one > 0);",
            options: 'security_barrier=true, check_option=local' },
          { schema: 'public', name: 'views_b', definition: " SELECT id AS one,\n    st AS \"The Status\"\n   FROM views_t;" }
        ]
      ).or eq(
        # PostgreSQL 14 and 15 name the table of every column
        [
          { schema: 'public', name: 'views_a', definition: " SELECT views_b.one\n   FROM views_b\n  WHERE (views_b.one > 0);",
            options: 'security_barrier=true, check_option=local' },
          { schema: 'public', name: 'views_b',
            definition: " SELECT views_t.id AS one,\n    views_t.st AS \"The Status\"\n   FROM views_t;" }
        ]
      )
    end

    it 'returns the column defaults of a view' do
      connection.execute(<<~SQL)
        CREATE VIEW views_a AS SELECT id, st AS "Status" FROM views_t;
        ALTER VIEW views_a ALTER COLUMN "Status" SET DEFAULT 'it''s new', ALTER COLUMN id SET DEFAULT 1 + 1;
      SQL

      expect(views.first[:column_defaults]).to eq(
        [{ column: 'id', default: '(1 + 1)' }, { column: 'Status', default: "'it''s new'::character varying" }]
      )
    end

    it 'prints conditions the way they are printed after a reload' do
      connection.execute("CREATE VIEW views_a AS SELECT st FROM views_t WHERE id BETWEEN 1 AND 2 AND st IN ('a', 'b')")

      expect(views.first[:definition].delete('.').gsub('views_t', '')).to end_with(
        "WHERE ((id >= 1) AND (id <= 2) AND ((st)::text = ANY (ARRAY[('a'::character varying)::text, ('b'::character varying)::text])));"
          .delete('.')
      )
    end

    # pg_get_viewdef leaves the schema out for whatever the session's search_path finds
    it 'does not depend on the search_path of the session' do
      connection.execute(<<~SQL)
        CREATE SCHEMA views_other;
        CREATE TABLE views_other.views_t (id integer);
        CREATE VIEW views_a AS SELECT a.id FROM views_t a, views_other.views_t b;
      SQL
      definitions = ['public', "''", 'views_other, public'].map do |search_path|
        connection.execute("SET LOCAL search_path TO #{search_path}")
        adapter.with_dump_session(connection, '"$user", public') { views.first[:definition] }
      end

      expect(definitions.uniq.size).to eq(1)
      expect(definitions.first).to end_with("FROM views_t a,\n    views_other.views_t b;")
    end
  end

  describe '#fetch_materialized_views' do
    it 'returns materialized views by name, with their indexes and comment' do
      connection.execute(<<~SQL)
        CREATE MATERIALIZED VIEW views_b AS SELECT 1 AS n;
        CREATE MATERIALIZED VIEW views_a AS SELECT n FROM views_b WITH NO DATA;
        CREATE UNIQUE INDEX views_unique ON views_b (n);
        CREATE INDEX "views Index" ON views_b ((n + 1)) WHERE n BETWEEN 1 AND 2 AND n <> 0;
        ALTER INDEX "views Index" ALTER COLUMN 1 SET STATISTICS 5;
        COMMENT ON MATERIALIZED VIEW views_b IS 'One';
      SQL

      views = adapter.fetch_materialized_views(connection)

      expect(views.pluck(:name)).to eq(%w[views_a views_b])
      expect(views.first.keys).to eq(%i[schema name definition indexes])
      expect(views.last).to match(
        schema: 'public', name: 'views_b', definition: ' SELECT 1 AS n;', comment: 'One',
        indexes: [
          a_hash_including(
            name: 'views Index', statistics_targets: { '1' => 5 },
            definition: 'CREATE INDEX "views Index" ON public.views_b USING btree (((n + 1))) WHERE ((n >= 1) AND (n <= 2) AND (n <> 0))'
          ),
          a_hash_including(name: 'views_unique', definition: 'CREATE UNIQUE INDEX views_unique ON public.views_b USING btree (n)')
        ]
      )
    end

    it 'returns every setting that differs from the defaults' do
      connection.execute(<<~SQL)
        CREATE ACCESS METHOD views_heap TYPE TABLE HANDLER heap_tableam_handler;
        CREATE MATERIALIZED VIEW views_a (n, label, plain) USING views_heap
          WITH (fillfactor = 70, toast.autovacuum_enabled = false) AS SELECT id, st, 'x'::text FROM views_t;
        ALTER MATERIALIZED VIEW views_a
          ALTER COLUMN n SET STATISTICS 0, ALTER COLUMN n SET (n_distinct = -0.5, n_distinct_inherited = 5),
          ALTER COLUMN label SET STORAGE EXTERNAL, ALTER COLUMN label SET COMPRESSION pglz;
        CREATE INDEX views_index ON views_a (n);
        ALTER MATERIALIZED VIEW views_a CLUSTER ON views_index;
        CREATE STATISTICS views_stats ON n, label FROM views_a;
      SQL

      expect(adapter.fetch_materialized_views(connection).first).to include(
        access_method: 'views_heap',
        storage_parameters: 'fillfactor=70, toast.autovacuum_enabled=false',
        cluster_index: 'views_index',
        column_settings: [
          { column: 'n', statistics: 0, options: "n_distinct='-0.5', n_distinct_inherited=5" },
          { column: 'label', storage: 'EXTERNAL', compression: 'pglz' }
        ],
        statistics: [a_hash_including(name: 'views_stats', definition: 'CREATE STATISTICS public.views_stats ON n, label FROM views_a')]
      )
    end
  end
end
