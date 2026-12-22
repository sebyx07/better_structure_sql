# frozen_string_literal: true

module SchemaFuzzer
  # Column types of PostgreSQL with literals and expressions each accepts
  #
  # Families decide which defaults, checks and generation expressions fit a column.
  module PostgresqlTypes
    TYPES = {
      number: ['smallint', 'integer', 'bigint', 'numeric', 'numeric(10,2)', 'numeric(5,0)', 'real', 'double precision', 'int4', 'decimal(8)'],
      text: ['text', 'varchar', 'varchar(30)', 'character varying(255)', 'char(5)', 'bpchar', 'name'],
      # One byte, so only ASCII fits
      char: ['"char"'],
      boolean: ['boolean'],
      date: ['date'],
      time: ['time', 'time(3)', 'time with time zone', 'timetz(0)'],
      timestamp: ['timestamp', 'timestamp(0)', 'timestamp(6)', 'timestamptz', 'timestamptz(3)', 'timestamp with time zone'],
      interval: ['interval', 'interval(3)', 'interval year to month', 'interval day to second(2)', 'interval hour'],
      uuid: ['uuid'],
      json: ['json'],
      jsonb: ['jsonb'],
      bytea: ['bytea'],
      inet: %w[inet cidr],
      macaddr: %w[macaddr macaddr8],
      bit: ['bit(4)'],
      varbit: ['bit varying', 'bit varying(8)'],
      point: ['point'],
      box: ['box'],
      tsvector: ['tsvector'],
      tsquery: ['tsquery'],
      xml: ['xml'],
      money: ['money'],
      oid: %w[oid regclass regtype regproc],
      range: ['int4range'],
      daterange: ['daterange'],
      tstzrange: ['tstzrange'],
      multirange: ['int4multirange'],
      text_array: ['text[]', 'varchar[]', 'varchar(5)[]', 'char(3)[]'],
      number_array: ['integer[]', 'bigint[]', 'smallint[]', 'numeric(10,2)[]'],
      vector: ['int2vector'],
      other: %w[line lseg path polygon circle pg_lsn jsonpath xid8 txid_snapshot]
    }.freeze
    COMMON = %i[number number number text text text text boolean date timestamp timestamp uuid jsonb text_array number_array].freeze

    DEFAULTS = {
      number: ['0', '-1', "- '0'::integer", '1 + 2', "'42'", 'abs(-5)', '+7', '(2 * (3 + 4))', 'length(\'a;b\')', '1::smallint', 'NULL', "('5'::text)::integer"],
      char: ["'a'", "''''", "'\\'", "';'"],
      boolean: ['true', 'false', '(1 > 2)', '(NOT false)', "'t'", '(NULL IS NULL)'],
      date: ['CURRENT_DATE', "'1999-12-31'", "'infinity'", "('now'::text)::date", "(CURRENT_DATE + '1 mon'::interval)", "'0044-03-15 BC'"],
      time: ["'12:34:56.789'", "'00:00'", 'LOCALTIME'],
      timestamp: [
        'now()', 'CURRENT_TIMESTAMP', 'CURRENT_TIMESTAMP(3)', 'LOCALTIMESTAMP(0)', "'2020-01-02 03:04:05.678901'", "'-infinity'",
        "timezone('utc'::text, now())", "(now() + '1 day 02:03:04'::interval)", "(now() AT TIME ZONE 'Europe/Bucharest')", "'epoch'",
        "'2020-01-02 03:04:05+05'::timestamptz"
],
      interval: ["'1 year 2 mons -3 days'", "INTERVAL '1' DAY", "'-1 day +02:03:04.5'", "'P1Y2M3DT4H5M6S'", "'0'"],
      uuid: ['gen_random_uuid()', "'00000000-0000-0000-0000-000000000000'", "md5('x')::uuid"],
      json: ["'{}'", %q('{"a": "it''s \\\\ \"q\" \n", "b": [1, null]}'), "json_build_object('a', 1)"],
      jsonb: ["'{}'", "'[]'::jsonb", %q('{"a": "it''s; -- no", "b": [1, null]}'), "jsonb_build_array('a', 'b')"],
      bytea: ["'\\xdeadbeef'", "''", "decode('ff', 'hex')", "'a\\\\000b'::bytea"],
      inet: ["'127.0.0.1'", "'::1/128'", "'10.0.0.0/8'"],
      macaddr: ["'08:00:2b:01:02:03'"],
      bit: ["B'1010'", "X'F'", "'0101'"],
      varbit: ["B'101'", "''"],
      point: ["'(1,2)'", 'point(0, -1.5)'],
      box: ["'((0,0),(1,1))'"],
      tsvector: ["to_tsvector('english', 'a b')", "'a:1 b:2'", "'''it''''s'' b'"],
      tsquery: ["'a & b'", "to_tsquery('simple', 'a | b')"],
      xml: ["'<a>it''s</a>'", "XMLPARSE(CONTENT 'x')", 'xmlelement(name "Foo Bar", xmlattributes(1 AS a), 2)'],
      money: ["'1.23'", '0::money'],
      oid: ["'0'"],
      range: ["'[1,10)'", "int4range(1, 5, '[]')", "'empty'", "'(,)'"],
      daterange: ["'[2020-01-01,infinity)'", 'daterange(CURRENT_DATE, NULL)'],
      tstzrange: ["tstzrange(now(), NULL, '[)')", "'[2020-01-01 00:00+00,)'"],
      multirange: ["'{[1,3),[5,8)}'", "'{}'"],
      text_array: ["'{}'", "ARRAY['a', 'it''s']", "'{a,\"b, c\"}'", "ARRAY['a', 'b']::varchar[]", "string_to_array('a;b', ';')"],
      number_array: ["'{1,2}'", 'ARRAY[1, 2]', 'ARRAY[]::integer[]', "'[0:1]={1,2}'"],
      vector: ["'1 2'"],
      other: []
    }.freeze

    # Boolean expressions over a column (%s: the quoted column); immutable, so indexes and checks can use them
    PREDICATES = {
      number: [
        '%s > 0', '%s BETWEEN -1 AND 10', '%s IN (1, 2, 3)', '(%s + 1) <> 0', '%s IS DISTINCT FROM 5', '%s >= 0 AND %s < 100', '%s = ANY (ARRAY[1, 2])',
        'NOT (%s = 3 OR %s = 4)', "%s <> '7'", '%s BETWEEN 1 AND CASE WHEN %s > 5 THEN 10 ELSE 20 END', 'ROW(%s, 1) IS DISTINCT FROM ROW(2, 3)',
        '%s BETWEEN 1 AND 5 AND (%s > 2 OR %s < 4)', '(%s, 1) < (5, 6)'
],
      text: [
        "%s <> ''", 'length(%s) > 3', "%s IN ('a', 'it''s', 'x, y')", "%s LIKE '%%\\_x' ESCAPE '\\'", "%s ~ '^\\d+(;|$)'", "%s = ANY (ARRAY['a::text[]', 'b'])",
        "%s SIMILAR TO 'a%%'", "%s !~~ '-- %%'", "lower(%s) = 'x'", "%s::text NOT IN ('$$', E'\\n\\n\\n')", "COALESCE(%s, '') = ''"
],
      char: ["%s <> 'x'", "%s IN ('a', 'b')"],
      boolean: ['%s', '%s IS NOT FALSE', 'NOT %s'],
      date: ["%s > '2020-01-01'", "%s <> 'infinity'::date"],
      timestamp: ['%s IS NOT NULL', "%s > '2020-01-01 00:00:00'", "%s = ANY (ARRAY['2020-01-01'::date, '2021-01-01'::date])"],
      interval: ["%s > '1 day'::interval"],
      uuid: ["%s <> '00000000-0000-0000-0000-000000000000'"],
      jsonb: ["%s ? 'a'", "jsonb_typeof(%s) = 'object'", "(%s ->> 'k') = 'v'", "%s @> '{\"a\": 1}'"],
      json: ["json_typeof(%s) = 'object'"],
      inet: ["%s << '10.0.0.0/8'"],
      range: ['NOT isempty(%s)', '%s @> 1'],
      tsvector: ["%s @@ 'a'::tsquery"],
      text_array: ["%s::text[] && ARRAY['a', 'b']", "'a'::varchar = ANY (%s::varchar[])", "'b' = ANY (%s)"],
      number_array: ['2.5 = ANY (%s)', 'cardinality(ARRAY[%s]) = 0', '3 <> ALL (%s)'],
      vector: ['1 = ANY (%s)', '1.5 = ANY (ARRAY[%s[0], 2])'],
      array: ['cardinality(%s) < 5', '%s IS NOT NULL', 'array_ndims(%s) = 1', "%s <> '{}'"],
      composite: ['(%s).a IS NOT NULL']
    }.freeze

    # An array as an element of an array: the server casts it as a whole, and prints that differently after a reload.
    # A dump that casts it like a scalar loads into something else, or not at all.
    NESTED_ARRAYS = {
      text: [
        "%s = ANY (ARRAY[ARRAY['a'::varchar, 'b']])", "%s <> ALL (ARRAY[string_to_array(%s, ',')::varchar[], ARRAY['x'::varchar]])",
        "%s = ANY (ARRAY[(ARRAY['a'::varchar, %s])[1:1]])", "%s = ANY (ARRAY[lower(%s)::varchar, 'it''s'])"
      ],
      number: ['%s = ANY (ARRAY[ARRAY[1, 2], ARRAY[3, 4]]::numeric[])', "%s <> ALL (ARRAY['{1,2}'::integer[]]::numeric[])", "%s = ANY (ARRAY['1 2'::int2vector]::bigint[])"],
      timestamp: ["%s = ANY (ARRAY[ARRAY['2020-01-01'::date]])"],
      text_array: ["'a'::text <> ALL (ARRAY[%s])", "'b' = ANY (ARRAY[%s, %s])", "ARRAY[%s, ARRAY['x']]::text[] <> '{}'", "'c' = ANY (ARRAY[%s[1], 'd'::varchar])"],
      number_array: ['5 <> ALL (ARRAY[%s])', '1.5 = ANY (ARRAY[%s])', '3::bigint = ANY (ARRAY[%s, %s])', '1.5 = ANY (ARRAY[%s[1], 2])'],
      vector: ['1.5 = ANY (ARRAY[%s])', '3::bigint = ANY (ARRAY[%s, %s])']
    }.freeze

    # Immutable scalar expressions over a column, for expression indexes, generated columns and views
    EXPRESSIONS = {
      number: ['(%s + 1)', 'abs(%s)', '(%s * 2 - 1)', '(- %s)'],
      text: [
        'lower(%s)', "(%s || ' ''x'' ')", "COALESCE(%s, 'a, b')", 'length(%s)', "replace(%s, '\\', '--')", "md5(%s || E'\\n\\n\\n')", '(%s)::varchar(10)',
        "CASE WHEN %s = 'a' THEN 1 ELSE 2 END"
],
      date: ["(%s + '1 day'::interval)", 'EXTRACT(year FROM %s)'],
      jsonb: ["(%s ->> 'key')", "(%s #>> '{a,\"b c\"}')", "((%s -> 'n')::text)"],
      range: ['lower(%s)'],
      text_array: ['cardinality(%s)', '(%s)[1]', '(%s)[1:2]::text[]'],
      number_array: ['cardinality(%s)', '((%s)[1] + 1)'],
      array: ['cardinality(%s)', '(%s)[1]', 'array_length(%s, 1)'],
      composite: ['(%s).a'],
      char: ['(%s)::text'],
      boolean: ['(NOT %s)', '(%s IS TRUE)']
    }.freeze

    COLLATIONS = ['"C"', '"POSIX"', 'pg_catalog."C"', '"und-x-icu"', '"en-US-x-icu"'].freeze
  end
end
