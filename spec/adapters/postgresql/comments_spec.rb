# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../lib/better_structure_sql/adapters/postgresql_adapter'
require_relative '../../support/query_log'

class CommentsSourceRecord < ActiveRecord::Base
  self.abstract_class = true
end

# Runs on a real server: what matters is what pg_description holds and what COMMENT ON accepts.
RSpec.describe BetterStructureSql::Adapters::Postgresql::Comments do
  let(:connection) { ActiveRecord::Base.connection }
  let(:adapter)    { BetterStructureSql::Adapters::PostgresqlAdapter.new(connection) }
  let(:config)     { BetterStructureSql::Configuration.new }

  before { skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i) }

  def statements
    generator = BetterStructureSql::Generators::CommentGenerator.new(config, adapter)
    adapter.fetch_comments(connection).map { |comment| generator.generate(comment) }
  end

  def section
    BetterStructureSql::SectionBuilder.new(config, connection, adapter).build.find { |section| section.kind == :comments }
  end

  it 'reads every kind of object in one query, new kinds after the ones dumped since 0.2' do
    connection.execute(<<~SQL)
      CREATE TYPE comments_mood AS ENUM ('happy');
      CREATE TYPE comments_address AS (street text, zip text);
      CREATE DOMAIN comments_email AS text CONSTRAINT has_at CHECK (VALUE ~ '@');
      CREATE TABLE comments_b (id serial PRIMARY KEY, a integer, z integer, CONSTRAINT positive CHECK (a > 0));
      CREATE TABLE "comments_A" (id integer);
      CREATE INDEX comments_by_a ON comments_b (a);
      CREATE VIEW comments_view AS SELECT a FROM comments_b;
      CREATE MATERIALIZED VIEW comments_matview AS SELECT a FROM comments_b;
      CREATE INDEX comments_matview_a ON comments_matview (a);
      CREATE FUNCTION comments_touch() RETURNS trigger LANGUAGE plpgsql AS 'BEGIN RETURN NEW; END';
      CREATE PROCEDURE comments_reset(id integer) LANGUAGE plpgsql AS 'BEGIN END';
      CREATE AGGREGATE comments_total(integer) (SFUNC = int4pl, STYPE = integer);
      CREATE CONSTRAINT TRIGGER comments_check AFTER INSERT ON comments_b FOR EACH ROW EXECUTE FUNCTION comments_touch();

      COMMENT ON TRIGGER comments_check ON comments_b IS 'trigger';
      COMMENT ON CONSTRAINT comments_check ON comments_b IS 'its constraint';
      COMMENT ON CONSTRAINT positive ON comments_b IS 'check';
      COMMENT ON CONSTRAINT comments_b_pkey ON comments_b IS 'primary key';
      COMMENT ON SEQUENCE comments_b_id_seq IS 'serial';
      COMMENT ON AGGREGATE comments_total(integer) IS 'aggregate';
      COMMENT ON CONSTRAINT has_at ON DOMAIN comments_email IS 'domain check';
      COMMENT ON DOMAIN comments_email IS 'domain';
      COMMENT ON COLUMN comments_address.zip IS 'attribute';
      COMMENT ON TYPE comments_address IS 'composite';
      COMMENT ON TYPE comments_mood IS 'enum';
      COMMENT ON PROCEDURE comments_reset IS 'procedure';
      COMMENT ON FUNCTION comments_touch IS 'function';
      COMMENT ON VIEW comments_view IS 'view';
      COMMENT ON INDEX comments_matview_a IS 'matview index';
      COMMENT ON INDEX comments_by_a IS 'index';
      COMMENT ON COLUMN comments_view.a IS 'view column';
      COMMENT ON COLUMN comments_matview.a IS 'matview column';
      COMMENT ON COLUMN comments_b.z IS 'second';
      COMMENT ON COLUMN comments_b.a IS 'first';
      COMMENT ON TABLE comments_b IS 'table';
      COMMENT ON TABLE "comments_A" IS 'other table';
      COMMENT ON MATERIALIZED VIEW comments_matview IS 'emitted by its own generator';
    SQL

    expect(QueryLog.record(connection) { adapter.fetch_comments(connection) }.size).to eq(1)
    expect(statements).to eq(<<~SQL.lines(chomp: true))
      COMMENT ON TABLE "comments_A" IS 'other table';
      COMMENT ON TABLE "comments_b" IS 'table';
      COMMENT ON COLUMN "comments_b"."a" IS 'first';
      COMMENT ON COLUMN "comments_b"."z" IS 'second';
      COMMENT ON COLUMN "comments_matview"."a" IS 'matview column';
      COMMENT ON COLUMN "comments_view"."a" IS 'view column';
      COMMENT ON INDEX "comments_by_a" IS 'index';
      COMMENT ON INDEX "comments_matview_a" IS 'matview index';
      COMMENT ON VIEW "comments_view" IS 'view';
      COMMENT ON FUNCTION comments_touch() IS 'function';
      COMMENT ON PROCEDURE comments_reset(IN id integer) IS 'procedure';
      COMMENT ON TYPE "comments_address" IS 'composite';
      COMMENT ON TYPE "comments_mood" IS 'enum';
      COMMENT ON COLUMN "comments_address"."zip" IS 'attribute';
      COMMENT ON DOMAIN "comments_email" IS 'domain';
      COMMENT ON CONSTRAINT "has_at" ON DOMAIN "comments_email" IS 'domain check';
      COMMENT ON AGGREGATE comments_total(integer) IS 'aggregate';
      COMMENT ON SEQUENCE "comments_b_id_seq" IS 'serial';
      COMMENT ON CONSTRAINT "comments_b_pkey" ON "comments_b" IS 'primary key';
      COMMENT ON CONSTRAINT "comments_check" ON "comments_b" IS 'its constraint';
      COMMENT ON CONSTRAINT "positive" ON "comments_b" IS 'check';
      COMMENT ON TRIGGER "comments_check" ON "comments_b" IS 'trigger';
    SQL
  end

  it 'lists columns in table order, those of an inheritance child by name: a reload can move them' do
    connection.execute(<<~SQL)
      CREATE TABLE comments_parent (b integer, a integer);
      CREATE TABLE comments_child (z integer, b integer, a integer);
      ALTER TABLE comments_child INHERIT comments_parent;
      COMMENT ON COLUMN comments_parent.a IS 'a';
      COMMENT ON COLUMN comments_parent.b IS 'b';
      COMMENT ON COLUMN comments_child.a IS 'a';
      COMMENT ON COLUMN comments_child.b IS 'b';
      COMMENT ON COLUMN comments_child.z IS 'z';
    SQL
    columns = adapter.fetch_comments(connection).map { |comment| comment.values_at(:parent, :object_name).join('.') }

    expect(columns).to eq(%w[comments_child.a comments_child.b comments_child.z comments_parent.b comments_parent.a])
  end

  it 'names routines by a signature COMMENT ON accepts' do
    connection.execute(<<~SQL)
      CREATE SCHEMA comments_types;
      CREATE TYPE comments_types.mood AS ENUM ('happy');
      CREATE FUNCTION comments_f(a comments_types.mood, "the b" text DEFAULT 'x', OUT c integer, VARIADIC d integer[] DEFAULT '{}')
        LANGUAGE sql AS 'SELECT 1';
      CREATE FUNCTION comments_f(integer) RETURNS TABLE (x integer) LANGUAGE sql AS 'SELECT 1';
      CREATE FUNCTION comments_f_2() RETURNS integer LANGUAGE sql AS 'SELECT 1';
      CREATE PROCEDURE "comments P"(a integer, INOUT b integer) LANGUAGE plpgsql AS 'BEGIN END';
      CREATE AGGREGATE comments_count(*) (SFUNC = int8inc, STYPE = int8, INITCOND = '0');
      CREATE AGGREGATE comments_pick(float8 ORDER BY anyelement)
        (SFUNC = ordered_set_transition, STYPE = internal, FINALFUNC = percentile_disc_final, FINALFUNC_EXTRA);
      COMMENT ON FUNCTION comments_f(comments_types.mood, text, integer[]) IS '1';
      COMMENT ON FUNCTION comments_f(integer) IS '2';
      COMMENT ON FUNCTION comments_f_2() IS '3';
      COMMENT ON PROCEDURE "comments P"(integer, integer) IS '4';
      COMMENT ON AGGREGATE comments_count(*) IS '5';
      COMMENT ON AGGREGATE comments_pick(float8 ORDER BY anyelement) IS '6';
    SQL

    expect(statements).to eq(<<~SQL.lines(chomp: true))
      COMMENT ON FUNCTION comments_f(a comments_types.mood, "the b" text, OUT c integer, VARIADIC d integer[]) IS '1';
      COMMENT ON FUNCTION comments_f(integer) IS '2';
      COMMENT ON FUNCTION comments_f_2() IS '3';
      COMMENT ON PROCEDURE "comments P"(IN a integer, INOUT b integer) IS '4';
      COMMENT ON AGGREGATE comments_count(*) IS '5';
      COMMENT ON AGGREGATE comments_pick(double precision ORDER BY anyelement) IS '6';
    SQL
    expect { statements.each { |statement| connection.execute(statement) } }.not_to raise_error
  end

  # PostgreSQL looks a bare name up in pg_catalog first, whatever the search path says
  it 'writes the schema of objects named like a built-in one, and only of those' do
    connection.execute(<<~SQL)
      CREATE FUNCTION public.btrim(a text) RETURNS text LANGUAGE sql AS 'SELECT $1';
      CREATE FUNCTION public.btrim(a integer) RETURNS integer LANGUAGE sql AS 'SELECT $1';
      CREATE AGGREGATE public.sum(integer) (SFUNC = int4larger, STYPE = integer);
      CREATE TYPE public.point AS ENUM ('a');
      CREATE TYPE public.path AS (x integer);
      CREATE DOMAIN public.money AS integer CONSTRAINT positive CHECK (VALUE > 0);
      CREATE TABLE public.pg_class (id integer CONSTRAINT small CHECK (id < 9));
      CREATE INDEX pg_am ON public.pg_class (id);
      COMMENT ON FUNCTION public.btrim(text) IS 'mine';
      COMMENT ON FUNCTION public.btrim(integer) IS 'other arguments';
      COMMENT ON AGGREGATE public.sum(integer) IS 'mine';
      COMMENT ON TYPE public.point IS 'mine';
      COMMENT ON COLUMN public.path.x IS 'path is no relation of pg_catalog';
      COMMENT ON DOMAIN public.money IS 'mine';
      COMMENT ON CONSTRAINT positive ON DOMAIN public.money IS 'mine';
      COMMENT ON TABLE public.pg_class IS 'mine';
      COMMENT ON COLUMN public.pg_class.id IS 'mine';
      COMMENT ON INDEX public.pg_am IS 'mine';
      COMMENT ON CONSTRAINT small ON public.pg_class IS 'mine';
    SQL

    expect(statements).to eq(<<~SQL.lines(chomp: true))
      COMMENT ON TABLE "public"."pg_class" IS 'mine';
      COMMENT ON COLUMN "public"."pg_class"."id" IS 'mine';
      COMMENT ON INDEX "public"."pg_am" IS 'mine';
      COMMENT ON FUNCTION btrim(a integer) IS 'other arguments';
      COMMENT ON FUNCTION "public".btrim(a text) IS 'mine';
      COMMENT ON TYPE "public"."point" IS 'mine';
      COMMENT ON COLUMN "path"."x" IS 'path is no relation of pg_catalog';
      COMMENT ON DOMAIN "public"."money" IS 'mine';
      COMMENT ON CONSTRAINT "positive" ON DOMAIN "public"."money" IS 'mine';
      COMMENT ON AGGREGATE "public".sum(integer) IS 'mine';
      COMMENT ON CONSTRAINT "small" ON "public"."pg_class" IS 'mine';
    SQL
  end

  it 'reads the comment of the multirange type that comes with a range, but not when an extension owns the range' do
    connection.execute(<<~SQL)
      CREATE TYPE comments_span AS RANGE (subtype = float8, multirange_type_name = "comments Spans");
      CREATE TYPE comments_other AS RANGE (subtype = float8);
      COMMENT ON TYPE comments_span IS 'one';
      COMMENT ON TYPE "comments Spans" IS 'several';
      COMMENT ON TYPE comments_other_multirange IS 'extension';
      CREATE EXTENSION IF NOT EXISTS citext;
      ALTER EXTENSION citext ADD TYPE comments_other;
    SQL

    expect(statements).to eq([%(COMMENT ON TYPE "comments Spans" IS 'several';), %(COMMENT ON TYPE "comments_span" IS 'one';)])
    config.include_custom_types = false
    expect(section).to be_nil
  end

  it 'skips what an extension owns, and the objects the dump leaves out' do
    connection.execute(<<~SQL)
      CREATE SCHEMA comments_other;
      CREATE TABLE comments_other.elsewhere (id integer PRIMARY KEY);
      COMMENT ON TABLE comments_other.elsewhere IS 'other schema';
      COMMENT ON CONSTRAINT elsewhere_pkey ON comments_other.elsewhere IS 'other schema';

      CREATE FOREIGN DATA WRAPPER comments_fdw;
      CREATE SERVER comments_server FOREIGN DATA WRAPPER comments_fdw;
      CREATE FOREIGN TABLE comments_remote (id integer, CONSTRAINT positive CHECK (id > 0)) SERVER comments_server;
      COMMENT ON FOREIGN TABLE comments_remote IS 'not dumped';
      COMMENT ON CONSTRAINT positive ON comments_remote IS 'not dumped';

      CREATE TABLE comments_member (id integer PRIMARY KEY, a integer);
      CREATE INDEX comments_member_a ON comments_member (a);
      COMMENT ON TABLE comments_member IS 'extension';
      COMMENT ON COLUMN comments_member.a IS 'extension';
      COMMENT ON INDEX comments_member_a IS 'extension';
      COMMENT ON CONSTRAINT comments_member_pkey ON comments_member IS 'extension';
      CREATE EXTENSION IF NOT EXISTS citext;
      ALTER EXTENSION citext ADD TABLE comments_member;
    SQL

    expect(statements).to be_empty
  end

  describe 'comments section' do
    before do
      connection.execute(<<~SQL)
        CREATE TABLE comments_t (id serial PRIMARY KEY);
        CREATE INDEX comments_t_index ON comments_t (id);
        CREATE VIEW comments_v AS SELECT id FROM comments_t;
        CREATE MATERIALIZED VIEW comments_m AS SELECT id FROM comments_t;
        CREATE INDEX comments_m_index ON comments_m (id);
        CREATE TYPE comments_pair AS (a integer, b integer);
        CREATE DOMAIN comments_d AS integer CONSTRAINT positive CHECK (VALUE > 0);
        CREATE FUNCTION comments_f() RETURNS trigger LANGUAGE plpgsql AS 'BEGIN RETURN NEW; END';
        CREATE CONSTRAINT TRIGGER comments_check AFTER INSERT ON comments_t FOR EACH ROW EXECUTE FUNCTION comments_f();
        CREATE TRIGGER comments_instead INSTEAD OF INSERT ON comments_v FOR EACH ROW EXECUTE FUNCTION comments_f();

        COMMENT ON COLUMN comments_t.id IS 'c';
        COMMENT ON INDEX comments_t_index IS 'c';
        COMMENT ON CONSTRAINT comments_t_pkey ON comments_t IS 'c';
        COMMENT ON SEQUENCE comments_t_id_seq IS 'c';
        COMMENT ON VIEW comments_v IS 'c';
        COMMENT ON COLUMN comments_v.id IS 'c';
        COMMENT ON COLUMN comments_m.id IS 'c';
        COMMENT ON INDEX comments_m_index IS 'c';
        COMMENT ON TYPE comments_pair IS 'c';
        COMMENT ON COLUMN comments_pair.a IS 'c';
        COMMENT ON DOMAIN comments_d IS 'c';
        COMMENT ON CONSTRAINT positive ON DOMAIN comments_d IS 'c';
        COMMENT ON FUNCTION comments_f() IS 'c';
        COMMENT ON TRIGGER comments_check ON comments_t IS 'c';
        COMMENT ON CONSTRAINT comments_check ON comments_t IS 'c';
        COMMENT ON TRIGGER comments_instead ON comments_v IS 'c';
      SQL
    end

    it 'names each statement after the table or object it belongs to' do
      expect(section.statements.map(&:name).tally).to eq(
        'comments_t' => 5, 'comments_t_id_seq' => 1, 'comments_v' => 3, 'comments_m' => 2, 'comments_pair' => 2,
        'comments_d' => 2, 'comments_f' => 1
      )
    end

    it 'leaves out comments on objects a toggle leaves out: they would not load' do
      %i[views materialized_views custom_types domains functions sequences triggers].each { |type| config.public_send(:"include_#{type}=", false) }

      expect(section.statements.map(&:sql)).to eq(<<~SQL.lines(chomp: true))
        COMMENT ON COLUMN "comments_t"."id" IS 'c';
        COMMENT ON INDEX "comments_t_index" IS 'c';
        COMMENT ON CONSTRAINT "comments_t_pkey" ON "comments_t" IS 'c';
      SQL
    end

    it 'leaves out the comment of a trigger with the view it is on' do
      config.include_views = false

      expect(section.statements.map(&:sql).grep(/TRIGGER/)).to eq([%(COMMENT ON TRIGGER "comments_check" ON "comments_t" IS 'c';)])
    end

    it 'is left out with include_comments' do
      config.include_comments = false

      expect(section).to be_nil
    end
  end

  # CREATE INDEX CONCURRENTLY cannot run, and so not fail, in the transaction of an example
  describe 'an index the dump skips because it is invalid' do
    before(:all) do
      skip 'requires a PostgreSQL DATABASE_URL' unless ActiveRecord::Base.connection.adapter_name.match?(/postg/i)

      base_config = ActiveRecord::Base.connection_db_config.configuration_hash
      @database_names = %w[source target].map { |role| "#{base_config[:database]}_comments_#{role}" }
      @database_names.each do |database|
        ActiveRecord::Base.connection.drop_database(database)
        ActiveRecord::Base.connection.create_database(database)
      end
      CommentsSourceRecord.establish_connection(base_config.merge(database: @database_names.first))
      with_target { ActiveRecord::Base.establish_connection(base_config.merge(database: @database_names.last)) }
    end

    after(:all) do
      next unless @database_names

      CommentsSourceRecord.remove_connection
      with_target { ActiveRecord::Base.remove_connection }
      @database_names.each { |database| ActiveRecord::Base.connection.drop_database(database) }
    end

    def with_target(&)
      ActiveRecord::Base.connected_to(role: :comments_target, &)
    end

    def dump(connection, path)
      config.output_path = path
      BetterStructureSql::Dumper.new(config, connection).dump(store_version: false)
    end

    it 'has no comment in the dump, unlike a partitioned index that misses a partition' do
      source = CommentsSourceRecord.connection
      source.execute(<<~SQL)
        CREATE TABLE comments_rows (id integer);
        INSERT INTO comments_rows VALUES (1), (1);
        CREATE TABLE comments_parts (id integer) PARTITION BY RANGE (id);
        CREATE TABLE comments_part PARTITION OF comments_parts FOR VALUES FROM (0) TO (9);
        CREATE INDEX comments_only ON ONLY comments_parts (id);
        COMMENT ON INDEX comments_only IS 'partition lacks its index';
      SQL
      expect { source.execute('CREATE UNIQUE INDEX CONCURRENTLY comments_failed ON comments_rows (id)') }.to raise_error(ActiveRecord::RecordNotUnique)
      source.execute("COMMENT ON INDEX comments_failed IS 'left behind'")

      Dir.mktmpdir do |dir|
        first = dump(source, File.join(dir, 'first.sql'))
        expect(first.scan(/^COMMENT ON .*/)).to eq([%(COMMENT ON INDEX "comments_only" IS 'partition lacks its index';)])

        with_target do
          BetterStructureSql::SchemaLoader.new(config).load
          expect(dump(ActiveRecord::Base.connection, File.join(dir, 'second.sql'))).to eq(first)
        end
      end
    end
  end
end
