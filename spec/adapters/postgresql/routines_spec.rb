# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../lib/better_structure_sql/adapters/postgresql_adapter'

# Runs on a real server: what matters is how PostgreSQL stores and deparses routines and triggers.
RSpec.describe BetterStructureSql::Adapters::PostgresqlAdapter do
  let(:connection) { ActiveRecord::Base.connection }
  let(:adapter)    { described_class.new(connection) }

  before { skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i) }

  describe '#fetch_functions' do
    def aggregates
      adapter.fetch_functions(connection).filter_map { |routine| routine[:aggregate] }
    end

    it 'returns functions, window functions and procedures with their definition, and no aggregate options' do
      connection.execute(<<~SQL)
        CREATE FUNCTION routines_f(a integer) RETURNS integer LANGUAGE sql IMMUTABLE STRICT AS 'SELECT a';
        CREATE PROCEDURE routines_p() LANGUAGE sql SECURITY DEFINER AS 'SELECT 1';
        CREATE FUNCTION routines_w(anyelement) RETURNS anyelement LANGUAGE internal WINDOW AS 'window_first_value';
      SQL

      expect(adapter.fetch_functions(connection)).to eq(
        [
          { schema: 'public', name: 'routines_f', arguments: 'a integer', return_type: 'integer', language: 'sql',
            volatility: 'IMMUTABLE', strict: true, security_definer: false, aggregate: nil,
            definition: "CREATE OR REPLACE FUNCTION public.routines_f(a integer)\n RETURNS integer\n LANGUAGE sql\n " \
                        "IMMUTABLE STRICT\nAS $function$SELECT a$function$\n" },
          { schema: 'public', name: 'routines_p', arguments: '', return_type: nil, language: 'sql',
            volatility: 'VOLATILE', strict: false, security_definer: true, aggregate: nil,
            definition: "CREATE OR REPLACE PROCEDURE public.routines_p()\n LANGUAGE sql\n SECURITY DEFINER\n" \
                        "AS $procedure$SELECT 1$procedure$\n" },
          { schema: 'public', name: 'routines_w', arguments: 'anyelement', return_type: 'anyelement', language: 'internal',
            volatility: 'VOLATILE', strict: false, security_definer: false, aggregate: nil,
            definition: "CREATE OR REPLACE FUNCTION public.routines_w(anyelement)\n RETURNS anyelement\n LANGUAGE internal\n " \
                        "WINDOW\nAS $function$window_first_value$function$\n" }
        ]
      )
    end

    it 'returns an aggregate with only the options that differ from the defaults' do
      connection.execute("CREATE AGGREGATE routines_total(integer) (SFUNC = int4pl, STYPE = integer, INITCOND = '0')")

      expect(adapter.fetch_functions(connection)).to eq(
        [
          { schema: 'public', name: 'routines_total', arguments: 'integer', return_type: 'integer', language: 'internal',
            volatility: 'IMMUTABLE', strict: false, security_definer: false, definition: nil,
            aggregate: { signature: 'public.routines_total(integer)', sfunc: 'pg_catalog.int4pl', stype: 'integer', initcond: '0' } }
        ]
      )
    end

    it 'returns every option of a moving aggregate, support functions qualified and quoted' do
      connection.execute(<<~SQL)
        CREATE FUNCTION "routines Add"(integer, integer) RETURNS integer LANGUAGE sql IMMUTABLE AS 'SELECT $1 + $2';
        CREATE FUNCTION routines_final(integer, integer) RETURNS integer LANGUAGE sql IMMUTABLE AS 'SELECT $1';
        CREATE AGGREGATE "routines Max"("the value" integer) (
          SFUNC = "routines Add", STYPE = integer, SSPACE = 64, FINALFUNC = routines_final, FINALFUNC_EXTRA, FINALFUNC_MODIFY = SHAREABLE,
          COMBINEFUNC = int4pl, INITCOND = '1', MSFUNC = int4pl, MINVFUNC = int4mi, MSTYPE = integer, MSSPACE = 32,
          MFINALFUNC = routines_final, MFINALFUNC_EXTRA, MFINALFUNC_MODIFY = READ_WRITE, MINITCOND = '2', SORTOP = >, PARALLEL = SAFE
        );
      SQL

      expect(aggregates).to eq(
        [
          { signature: 'public."routines Max"("the value" integer)', sfunc: 'public."routines Add"', stype: 'integer', sspace: 64,
            finalfunc: 'public.routines_final', finalfunc_extra: true, finalfunc_modify: 'SHAREABLE', combinefunc: 'pg_catalog.int4pl',
            initcond: '1', msfunc: 'pg_catalog.int4pl', minvfunc: 'pg_catalog.int4mi', mstype: 'integer', msspace: 32,
            mfinalfunc: 'public.routines_final', mfinalfunc_extra: true, mfinalfunc_modify: 'READ_WRITE', minitcond: '2',
            sortop: 'OPERATOR(pg_catalog.>)', parallel: 'SAFE' }
        ]
      )
    end

    it 'returns the planner support function of an aggregate' do
      skip 'CREATE AGGREGATE has SUPPORT from PostgreSQL 19 on' if connection.select_value('SHOW server_version_num').to_i < 190_000

      connection.execute("CREATE AGGREGATE routines_counted(*) (SFUNC = int8inc, STYPE = bigint, INITCOND = '0', SUPPORT = int8inc_support)")

      expect(aggregates).to eq([
        { signature: 'public.routines_counted(*)', sfunc: 'pg_catalog.int8inc', stype: 'bigint', initcond: '0',
          support: 'pg_catalog.int8inc_support' }
      ])
    end

    it 'returns the serialization functions of an aggregate with an internal state' do
      connection.execute(<<~SQL)
        CREATE AGGREGATE routines_avg(numeric) (
          SFUNC = numeric_avg_accum, STYPE = internal, FINALFUNC = numeric_avg, COMBINEFUNC = numeric_avg_combine,
          SERIALFUNC = numeric_avg_serialize, DESERIALFUNC = numeric_avg_deserialize, PARALLEL = RESTRICTED
        )
      SQL

      expect(aggregates).to eq(
        [
          { signature: 'public.routines_avg(numeric)', sfunc: 'pg_catalog.numeric_avg_accum', stype: 'internal',
            finalfunc: 'pg_catalog.numeric_avg', combinefunc: 'pg_catalog.numeric_avg_combine',
            serialfunc: 'pg_catalog.numeric_avg_serialize', deserialfunc: 'pg_catalog.numeric_avg_deserialize', parallel: 'RESTRICTED' }
        ]
      )
    end

    # FINALFUNC_MODIFY defaults to READ_ONLY for a normal aggregate, to READ_WRITE for an ordered-set one
    it 'returns ordered-set, hypothetical-set and argumentless aggregates' do
      connection.execute(<<~SQL)
        CREATE AGGREGATE routines_count(*) (SFUNC = int8inc, STYPE = bigint, INITCOND = '0');
        CREATE AGGREGATE routines_pct(float8 ORDER BY v anyelement) (
          SFUNC = ordered_set_transition, STYPE = internal, FINALFUNC = percentile_disc_final, FINALFUNC_EXTRA, FINALFUNC_MODIFY = READ_ONLY
        );
        CREATE AGGREGATE routines_rank(VARIADIC "any" ORDER BY VARIADIC "any") (
          SFUNC = ordered_set_transition_multi, STYPE = internal, FINALFUNC = rank_final, FINALFUNC_EXTRA, HYPOTHETICAL
        );
      SQL

      expect(aggregates).to eq(
        [
          { signature: 'public.routines_count(*)', sfunc: 'pg_catalog.int8inc', stype: 'bigint', initcond: '0' },
          { signature: 'public.routines_pct(double precision ORDER BY v anyelement)', sfunc: 'pg_catalog.ordered_set_transition',
            stype: 'internal', finalfunc: 'pg_catalog.percentile_disc_final', finalfunc_extra: true, finalfunc_modify: 'READ_ONLY' },
          { signature: 'public.routines_rank(VARIADIC "any" ORDER BY VARIADIC "any")', sfunc: 'pg_catalog.ordered_set_transition_multi',
            stype: 'internal', finalfunc: 'pg_catalog.rank_final', finalfunc_extra: true, hypothetical: true }
        ]
      )
    end

    it 'reads only types ActiveRecord can cast: it warns about the others on every dump' do
      connection.execute('CREATE AGGREGATE routines_total(integer) (SFUNC = int4pl, STYPE = integer)')

      expect { adapter.fetch_functions(connection) }.not_to output.to_stderr
    end

    it 'skips aggregates of an extension' do
      connection.execute(<<~SQL)
        CREATE EXTENSION IF NOT EXISTS unaccent;
        CREATE AGGREGATE routines_packaged(integer) (SFUNC = int4pl, STYPE = integer);
        ALTER EXTENSION unaccent ADD AGGREGATE routines_packaged(integer);
      SQL

      expect(adapter.fetch_functions(connection)).to eq([])
    end
  end

  describe '#fetch_dependencies' do
    it 'reports what an aggregate needs under the key of its fetch_functions entry' do
      connection.execute(<<~SQL)
        CREATE TYPE routines_state AS (n integer);
        CREATE FUNCTION z_routines_step(routines_state, integer) RETURNS routines_state LANGUAGE sql IMMUTABLE AS 'SELECT $1';
        CREATE FUNCTION z_routines_final(routines_state) RETURNS integer LANGUAGE sql IMMUTABLE AS 'SELECT 1';
        CREATE AGGREGATE a_routines_total(v integer) (SFUNC = z_routines_step, STYPE = routines_state, FINALFUNC = z_routines_final);
      SQL

      aggregate = adapter.fetch_functions(connection).find { |routine| routine[:aggregate] }
      expect(adapter.fetch_dependencies(connection)[BetterStructureSql::CreationOrder.function_key(aggregate)])
        .to include('function:z_routines_final(routines_state)', 'function:z_routines_step(routines_state, integer)')
    end
  end

  describe '#fetch_triggers' do
    before do
      connection.execute(<<~SQL)
        CREATE TABLE routines_docs (id integer);
        CREATE FUNCTION routines_note() RETURNS trigger LANGUAGE plpgsql AS 'BEGIN RETURN NULL; END';
      SQL
    end

    # One file per object: the clones exist once the trigger of the partitioned table was created
    it 'puts the firing mode of a partition one level after the trigger it belongs to' do
      connection.execute(<<~SQL)
        CREATE TABLE routines_events (id integer) PARTITION BY RANGE (id);
        CREATE TABLE a_routines_events PARTITION OF routines_events FOR VALUES FROM (0) TO (10) PARTITION BY RANGE (id);
        CREATE TABLE a_routines_events_rest PARTITION OF a_routines_events DEFAULT;
        CREATE TRIGGER note AFTER INSERT ON routines_events FOR EACH ROW EXECUTE FUNCTION routines_note();
        ALTER TABLE ONLY a_routines_events DISABLE TRIGGER note;
        ALTER TABLE ONLY a_routines_events_rest ENABLE REPLICA TRIGGER note;
      SQL

      expect(adapter.fetch_triggers(connection).map { |trigger| trigger.values_at(:table_name, :enabled, :inherited, :level) }).to eq(
        [
          ['routines_events', 'O', false, 0],
          ['a_routines_events', 'D', true, 1],
          ['a_routines_events_rest', 'R', true, 1]
        ]
      )
    end

    it 'skips triggers of foreign tables, which the dump does not create' do
      connection.execute(<<~SQL)
        CREATE FOREIGN DATA WRAPPER routines_wrapper;
        CREATE SERVER routines_server FOREIGN DATA WRAPPER routines_wrapper;
        CREATE FOREIGN TABLE routines_remote (id integer) SERVER routines_server;
        CREATE TRIGGER note AFTER INSERT ON routines_docs FOR EACH ROW EXECUTE FUNCTION routines_note();
        CREATE TRIGGER note AFTER INSERT ON routines_remote FOR EACH ROW EXECUTE FUNCTION routines_note();
      SQL

      expect(adapter.fetch_triggers(connection)).to eq(
        [
          { schema: 'public', name: 'note', table_name: 'routines_docs', enabled: 'O', inherited: false, level: 0,
            definition: 'CREATE TRIGGER note AFTER INSERT ON public.routines_docs FOR EACH ROW EXECUTE FUNCTION routines_note()' }
        ]
      )
    end
  end

  # PostgreSQL prints an IN list on a varchar column and a list of values differently once its own output was loaded
  describe 'definitions loaded from their own dump' do
    before do
      connection.execute(<<~SQL)
        CREATE TABLE routines_docs (id integer, status varchar(20), ok boolean);
        CREATE FUNCTION routines_note() RETURNS trigger LANGUAGE plpgsql AS 'BEGIN RETURN NULL; END';
        CREATE FUNCTION routines_atomic(st varchar, n integer) RETURNS bigint LANGUAGE sql BEGIN ATOMIC
          SELECT count(*) FROM (VALUES (1), (2)) v (x) WHERE n BETWEEN 1 AND 2 AND x > 0 AND st IN ('a', 'it''s');
        END;
        CREATE FUNCTION routines_default(x boolean DEFAULT 'a'::varchar IN ('a', 'b')) RETURNS boolean LANGUAGE sql AS 'SELECT x';
        CREATE FUNCTION routines_return(st varchar) RETURNS boolean LANGUAGE sql RETURN st IN ('a', 'b');
        CREATE TRIGGER routines_when AFTER UPDATE ON routines_docs FOR EACH ROW
          WHEN (NEW.id BETWEEN 1 AND 2 AND NEW.ok AND NEW.status IN ('a', 'b')) EXECUTE FUNCTION routines_note();
      SQL
    end

    def dump
      functions = adapter.fetch_functions(connection)
      triggers = adapter.fetch_triggers(connection)
      functions.map { |function| BetterStructureSql::Generators::FunctionGenerator.new(BetterStructureSql::Configuration.new, adapter).generate(function) } +
        triggers.map { |trigger| BetterStructureSql::Generators::TriggerGenerator.new(BetterStructureSql::Configuration.new, adapter).generate(trigger) }
    end

    it 'are dumped with the same text' do
      statements = dump
      connection.execute(<<~SQL)
        DROP FUNCTION routines_atomic, routines_default, routines_return;
        DROP TRIGGER routines_when ON routines_docs;
      SQL
      statements.each { |statement| connection.execute(statement) }

      expect(dump).to eq(statements)
    end
  end
end
