# frozen_string_literal: true

require 'rails_helper'
require_relative '../../support/postgresql_catalog'
require_relative '../../support/deparse_judge'
require_relative '../../../lib/better_structure_sql/adapters/postgresql_adapter'

RSpec.describe BetterStructureSql::Adapters::Postgresql::Deparse do
  let(:connection) { ActiveRecord::Base.connection }
  let(:adapter)    { BetterStructureSql::Adapters::PostgresqlAdapter.new(connection) }

  def stable(sql)
    adapter.send(:stable_sql, sql)
  end

  describe 'on text' do
    {
      'casts every element of an array instead of the array' => [
        "((st)::text <> ALL ((ARRAY['a'::character varying, 'it''s, (b)'::character varying, NULL::character varying])::text[]))",
        "((st)::text <> ALL (ARRAY[('a'::character varying)::text, ('it''s, (b)'::character varying)::text, (NULL::character varying)::text]))"
      ],
      'casts numbers, nested casts and casts to types of any name' => [
        '(f = ANY ((ARRAY[(b)::integer, 2, 2.5, (g(i, ARRAY[1, 2]))::"o,[d", ((x)::text)::other.code])::double precision[]))',
        '(f = ANY (ARRAY[((b)::integer)::double precision, (2)::double precision, (2.5)::double precision, ' \
        '((g(i, ARRAY[1, 2]))::"o,[d")::double precision, (((x)::text)::other.code)::double precision]))'
      ],
      'knows quoted, qualified and time types' => [
        '(ARRAY[1])::other."My ""Type"[] || (ARRAY[(b)::date])::timestamp(3) without time zone[]',
        'ARRAY[(1)::other."My ""Type"] || ARRAY[((b)::date)::timestamp(3) without time zone]'
      ],
      'flattens a condition that starts with one of the same operator' => [
        'CHECK ((((((a >= 1) AND (a <= 2)) AND b) AND c) OR (((a < 1) OR (a > 2)) OR d)))',
        'CHECK ((((a >= 1) AND (a <= 2) AND b AND c) OR ((a < 1) OR (a > 2) OR d)))'
      ],
      'flattens a condition that goes on with a CASE, which the server prints on a line of its own' => [
        "(((a >= 1) AND (a <=\n        CASE\n            WHEN b THEN 1\n        END)) AND\n        CASE\n            WHEN b THEN c\n        END)",
        "((a >= 1) AND (a <=\n        CASE\n            WHEN b THEN 1\n        END) AND\n        CASE\n            WHEN b THEN c\n        END)"
      ],
      'makes the minus part of a constant' => [
        '((id >= (- 1)) AND (n < (- 2.50)) AND (id = ANY ((ARRAY[(- 1), 2])::bigint[])))',
        "((id >= '-1'::integer) AND (n < '-2.50'::numeric) AND (id = ANY (ARRAY[('-1'::integer)::bigint, (2)::bigint])))"
      ],
      'drops the sign of a zero, which keeps its scale' => ['((id > (- 0)) OR (n > (- 0.00)))', '((id > 0) OR (n > 0.00))'],
      'gives a list of values the space of a subquery' => [
        ' SELECT column1 AS x FROM (VALUES (1), (2)) "*VALUES*"',
        ' SELECT column1 AS x FROM ( VALUES (1), (2)) "*VALUES*"'
      ],
      'gives a join without a condition the one it has after a reload' => [
        %( SELECT ' ON TRUE'::text AS "x ON TRUE" FROM ((a\n     FULL JOIN b ON TRUE)\n     LEFT JOIN c ON TRUE)),
        %( SELECT ' ON TRUE'::text AS "x ON TRUE" FROM ((a\n     FULL JOIN b ON (true))\n     LEFT JOIN c ON (true)))
      ]
    }.each do |behaviour, (deparsed, reloaded)|
      it(behaviour) { expect(stable(deparsed)).to eq(reloaded) }
    end

    it 'keeps the cast of an array when an element may be an array itself' do
      [
        'a', 'f()', "'a'::character varying, a", '(a)::character varying[]', "ARRAY['a'::character varying]", '(a)[1]', '( SELECT a)',
        'ROW(1, 2)', "ROW(1, 'a'::text)::other.pair", '(a || b)', "(('a'::text)::name || b)", "'1 2'::int2vector", "'1 2'::oidvector",
        "('a'::character varying COLLATE \"C\")"
      ].each do |elements|
        sql = "((st)::text <> ALL ((ARRAY[#{elements}])::text[]))"
        expect(stable(sql)).to eq(sql)
      end
    end

    it 'rewrites what is inside an array it keeps' do
      expect(stable('(ARRAY[f((ARRAY[1, 2])::numeric[]), (- 1)])::text[]')).to eq("(ARRAY[f(ARRAY[(1)::numeric, (2)::numeric]), '-1'::integer])::text[]")
    end

    it 'keeps everything it does not know' do
      [
        nil,
        '(a AND (b AND c))',
        '((a AND b) OR c)',
        '((a AND b) IS NOT TRUE)',
        '(f((a AND b)) AND c)',
        '(ARRAY[1, 2])::interval day to second[]',
        '(ARRAY[1, 2])::my_array_domain',
        '((- 3000000000) - (- x))',
        "((- '0'::double precision) + (- '-0'::real))",
        'f(- 1) + "f"(- 1)',
        'f(ARRAY[1, 2])::text[]',
        'sum(a) OVER (ORDER BY b ROWS BETWEEN 1 PRECEDING AND CURRENT ROW)',
        ' SELECT 1 WHERE (a IN ( VALUES (1)))',
        "not SQL) at all: it's \"((odd $ $1"
      ].each { |sql| expect(stable(sql)).to eq(sql) }
    end

    it 'says which text has a character the server cut in half' do
      expect { adapter.send(:stable_sql, %(CHECK ((a <> '\xC3'::"char")))) }
        .to raise_error(BetterStructureSql::IntrospectionError, /returned invalid text: CHECK \(\(a <> '\?'::"char"\)\)\. /)
      expect { adapter.send(:stable_sql, %('\xC3'::"char")) { 'column "t"."a"' } }
        .to raise_error(BetterStructureSql::IntrospectionError, /returned invalid text for column "t"\."a": '\?'::"char"\. /)
    end

    it 'does not look into strings, quoted names and function bodies' do
      hidden = "((a AND b) AND c) (VALUES (- 1) (ARRAY['a'::character varying])::text[] status IN ('a') AND id BETWEEN 1 AND 2"
      [
        "((x = '#{hidden.gsub("'", "''")}'::text))",
        "((x = E'\\\\''#{hidden.gsub("'", "''")}'::text))",
        "((\"#{hidden}\"\"\" = 1))",
        "AS $function$ ((don't #{hidden} $function$",
        "AS $functionx$ $function$ #{hidden} $function$ $functionx$"
      ].each { |sql| expect(stable(sql)).to eq(sql) }
    end
  end

  # The judge is the server, see DeparseJudge. Nothing here compares with the output of stable_sql.
  describe 'on every text of the round-trip fixtures' do
    before do
      skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i)

      PostgresqlCatalog.sql_files('fixtures/postgresql_round_trip', connection).each { |sql| connection.execute(sql) }
    end

    it 'gives the server the same expression' do
      expect(DeparseJudge.rewritten(connection).pluck('kind').uniq).to eq(
        [
          'check', 'default', 'domain check', 'domain default', 'exclusion', 'generated column', 'index', 'partition key', 'policy',
          'routine', 'rule', 'statistics', 'trigger', 'view'
        ]
      )
      expect(DeparseJudge.violations(connection)).to eq([])
    end
  end

  # What such an element is cast to depends on its type, which the text does not show. These stay as the server
  # prints them and are spelled differently after a reload, so they cannot be round-trip fixtures.
  describe 'on arrays that may hold arrays' do
    before do
      skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i)

      connection.execute(<<~SQL)
        CREATE DOMAIN deparse_code AS varchar(10);
        CREATE DOMAIN deparse_codes AS varchar(10)[];
        CREATE TYPE deparse_pair AS (code varchar, codes varchar[]);
        CREATE FUNCTION deparse_list() RETURNS varchar[] LANGUAGE sql IMMUTABLE AS $$SELECT '{a,b}'::varchar[]$$;
        CREATE TABLE deparse_t (
          st varchar, code deparse_code, n numeric, at timestamptz, nested varchar[], codes deparse_codes, numbers integer[], days date[], pair deparse_pair,
          CONSTRAINT deparse_numbers CHECK (n = ANY (ARRAY[numbers]) AND at = ANY (ARRAY[days, days]))
        );
        CREATE POLICY deparse_column ON deparse_t USING (st <> ALL (ARRAY[nested])) WITH CHECK (st = ANY (ARRAY[deparse_list()]));
        CREATE POLICY deparse_domain ON deparse_t USING (st = ANY (ARRAY[codes::varchar[], nested])) WITH CHECK (st::text = ANY (ARRAY[code, 'a'::deparse_code]));
        CREATE POLICY deparse_row ON deparse_t USING (st = ANY (ARRAY[(pair).codes])) WITH CHECK (st = ANY (ARRAY[(pair).code]));
        CREATE POLICY deparse_literal ON deparse_t USING (st = ANY (ARRAY[['a'::varchar, 'b'::varchar]])) WITH CHECK (st = ANY (ARRAY[(SELECT nested)]));
        CREATE INDEX deparse_index ON deparse_t (st) WHERE st = ANY (ARRAY['a'::varchar, 'b']) AND n = ANY (ARRAY[numbers, numbers]);
      SQL
    end

    it 'keeps the cast of the whole array' do
      texts = connection.select_values(<<~SQL)
        SELECT pg_get_expr(polqual, polrelid) FROM pg_policy UNION ALL SELECT pg_get_expr(polwithcheck, polrelid) FROM pg_policy
        UNION ALL SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'deparse_numbers'
      SQL

      expect(texts).to have_attributes(size: 9).and all(match(/\(ARRAY\[.*\]\)::\w[\w ]*\[\]/))
      expect(texts.map { |text| stable(text) }).to eq(texts)
    end

    it 'gives the server the same expression when another array is rewritten' do
      expect(DeparseJudge.rewritten(connection).pluck('name').grep(/deparse/)).to eq(['deparse_index'])
      expect(DeparseJudge.violations(connection)).to eq([])
    end

    it 'judges the default of a parent whose child has an identity column instead' do
      connection.execute(<<~SQL)
        CREATE TABLE deparse_parent (id integer NOT NULL DEFAULT -1::integer);
        CREATE TABLE deparse_child (id integer GENERATED ALWAYS AS IDENTITY) INHERITS (deparse_parent);
      SQL

      expect(DeparseJudge.rewritten(connection).pluck('name')).to include('deparse_parent.id')
      expect(DeparseJudge.violations(connection)).to eq([])
    end

    it 'is refused by the server when a rule casts the elements' do
      allow(PostgresqlCatalog).to receive(:stable) { |_, text| text.sub('(ARRAY[nested])::text[]', 'ARRAY[(nested)::text]') }

      expect(DeparseJudge.violations(connection)).to contain_exactly(start_with('policy deparse_column: '))
    end
  end

  # A second proof, by value: every combination of operands, NULL included, gives the same result
  describe 'on conditions' do
    before do
      skip 'requires a PostgreSQL DATABASE_URL' unless connection.adapter_name.match?(/postg/i)

      connection.execute(<<~SQL)
        CREATE TABLE deparse_t (id integer, st varchar(20), d date, ok boolean);
        INSERT INTO deparse_t
        SELECT id, st, d, ok FROM (VALUES (NULL), (0), (1), (2), (3), (5)) i (id), (VALUES (NULL), ('a'), ('b'), ('c'), ('it''s')) s (st),
          (VALUES (NULL), (date '2023-12-31'), ('2024-06-01'), ('2025-01-02')) dates (d), (VALUES (NULL), (true), (false)) o (ok);
      SQL
    end

    [
      "st IN ('a', 'it''s', NULL)",
      "id BETWEEN 1 AND 2 AND st <> ALL (ARRAY[ARRAY['a'::varchar, st]])",
      "id BETWEEN 1 AND 2 AND CASE WHEN ok THEN st = 'a' ELSE d IS NULL END",
      "st NOT IN ('a', 'b') OR CASE WHEN st IN ('(VALUES (1))', 'c') THEN ok END",
      "d BETWEEN '2024-01-01' AND '2025-01-01' AND ok",
      'id NOT BETWEEN 1 AND 2 OR ok OR id = 5',
      'id BETWEEN SYMMETRIC 2 AND 1 OR ok',
      '(id, ok) = (1, true) AND d IS NULL AND id BETWEEN 1 AND 2',
      'id::numeric IN (1, 2) AND id > -1::integer'
    ].each do |condition|
      it "selects the same rows for #{condition}" do
        connection.execute("CREATE VIEW deparse_v AS SELECT deparse_t.*, (#{condition}) AS result FROM deparse_t")
        printed = connection.select_value("SELECT pg_get_viewdef('deparse_v'::regclass)")
        rewritten = stable(printed)

        expect(rewritten).not_to eq(printed)
        rows = connection.select_values('SELECT v::text FROM deparse_v v ORDER BY 1')
        expect(rows.uniq.size).to eq(360)
        expect(connection.select_values("SELECT v::text FROM (#{rewritten.delete_suffix(';')}) v ORDER BY 1")).to eq(rows)
      end
    end
  end
end
