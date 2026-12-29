-- Expressions PostgreSQL prints differently after a reload, in every place where it prints one.
-- deparse_spec.rb takes the texts from the loaded fixtures and expects one of each kind.

CREATE TABLE deparse_items (
  id integer DEFAULT -1::integer,
  status varchar(20),
  code char(3),
  amount numeric(10,2),
  due date,
  active boolean,
  ready boolean GENERATED ALWAYS AS (due BETWEEN '2024-01-01' AND '2024-12-31' AND active AND status IN ('a', 'it''s')) STORED,
  CONSTRAINT deparse_check CHECK (id BETWEEN -1::integer AND 100 AND amount IN (1, 2.5) AND code = ANY (ARRAY['a'::varchar, 'b,c)'])),
  CONSTRAINT deparse_exclusion EXCLUDE (id WITH =) WHERE (status IN ('a', 'b') AND active)
);
CREATE INDEX deparse_index ON deparse_items ((status IN ('x', 'y'))) WHERE amount = ANY (ARRAY[1, 2]) AND id NOT BETWEEN 1 AND 2 AND active;
CREATE DOMAIN deparse_code AS varchar(10) DEFAULT 'a' CHECK (VALUE IN ('a', 'b'));
CREATE DOMAIN deparse_number AS integer DEFAULT -1::integer CHECK (VALUE BETWEEN 1 AND 5 AND VALUE <> 3);

CREATE VIEW deparse_view AS
  SELECT id, CASE WHEN status IN ('(a AND b)', 'it''s', NULL) THEN - (2.5) END AS marked
  FROM deparse_items
  WHERE due BETWEEN '2024-01-01' AND '2024-12-31' AND active AND status NOT IN ('a', 'b')
    AND (id NOT BETWEEN 1 AND 2 OR active OR status = 'c') AND (id, active) = (1, true);
ALTER VIEW deparse_view ALTER COLUMN id SET DEFAULT -1::integer;
CREATE VIEW deparse_values (code, label) AS VALUES (1, 'one'), (2, '(VALUES (2))');
CREATE MATERIALIZED VIEW deparse_materialized AS SELECT id, status, due FROM deparse_items WHERE status IN ('a', 'b');
CREATE INDEX deparse_partial ON deparse_materialized (id) WHERE due BETWEEN '2024-01-01' AND '2024-12-31' AND status IN ('a', 'b');

CREATE FUNCTION deparse_atomic(low integer DEFAULT -1::integer) RETURNS bigint LANGUAGE sql STABLE
  BEGIN ATOMIC SELECT count(*) FROM deparse_items WHERE status IN ('a', 'b') AND id BETWEEN 1 AND 2 AND active; END;
-- What only looks like such an expression: the text of a body and of a comment
CREATE FUNCTION deparse_text() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  -- don't touch: status IN ('a', 'b') AND ((id BETWEEN 1 AND 2) AND active) OR (- 1) > 0
  IF ((NEW.id >= 1) AND (NEW.id <= 2)) AND NEW.active AND NEW.status = ANY ((ARRAY['a'::character varying, 'b'::character varying])::text[]) THEN
    NEW.id := (- 1);
  END IF;
  RETURN NEW;
END
$$;
COMMENT ON FUNCTION deparse_text() IS 'It''s ((a AND b) AND c), status = ANY ((ARRAY[''a''::character varying])::text[]) or (- 1) BETWEEN 1 AND 2';

CREATE TRIGGER deparse_trigger BEFORE UPDATE ON deparse_items FOR EACH ROW
  WHEN (OLD.id BETWEEN 1 AND 2 AND NEW.active AND NEW.status IN ('a', 'b')) EXECUTE FUNCTION deparse_text();
ALTER TABLE deparse_items ENABLE ROW LEVEL SECURITY;
CREATE POLICY deparse_policy ON deparse_items USING (id BETWEEN 1 AND 2 AND active) WITH CHECK (status IN ('a', 'b') AND amount IN (1, 2));
CREATE RULE deparse_rule AS ON INSERT TO deparse_items WHERE NEW.id BETWEEN 1 AND 2 AND NEW.active AND NEW.status IN ('a', 'b') DO INSTEAD NOTHING;

-- Arrays of domains, rows and vectors, and a condition that goes on with a CASE, which stands on a line of its own.
-- An array that may hold arrays and is cast as a whole is spelled differently after a reload: see deparse_spec.rb.
CREATE DOMAIN deparse_codes AS varchar(10)[];
CREATE TYPE deparse_pair AS (code varchar, codes varchar[]);
CREATE TABLE deparse_nested (
  status varchar, amount numeric DEFAULT - '0.0'::numeric, codes deparse_codes, numbers integer[] DEFAULT ARRAY[- 0::integer, -1::integer, 1],
  scaled numeric DEFAULT - '0.00'::numeric, negative_zero double precision DEFAULT - '0'::float8, pair deparse_pair, vector int2vector
);
CREATE VIEW deparse_nested_view AS
  SELECT amount = ANY (ARRAY[1, amount::integer]) AS amounts, ARRAY['a'::varchar, 'b'::deparse_code]::text[] AS mixed,
    ARRAY[codes]::text[] AS array_domain, ARRAY['{a}'::varchar[]::deparse_codes]::text[] AS array_domain_constant,
    ARRAY[ROW('a'::varchar, '{a,b}'::varchar[])::deparse_pair, pair] AS pairs, ARRAY[vector, '1 2'::int2vector]::text[] AS vectors
  FROM deparse_nested
  WHERE amount BETWEEN 1 AND 2 AND CASE WHEN status IN ('a', 'b') THEN true ELSE amount BETWEEN 3 AND 4 AND CASE WHEN status = 'c' THEN true END END;
CREATE STATISTICS deparse_statistics ON (status IN ('a', 'b')), (amount * -1::integer) FROM deparse_nested;

-- Joins of tables that share no column: the server prints ON TRUE, and ON (true) after a reload
CREATE TABLE deparse_join_a (a integer);
CREATE TABLE deparse_join_b (b integer);
CREATE VIEW deparse_joins AS SELECT * FROM (deparse_join_a NATURAL LEFT JOIN deparse_join_b) NATURAL FULL JOIN (SELECT ' ON TRUE' AS c) AS third;
CREATE FUNCTION deparse_join_count() RETURNS bigint LANGUAGE sql
  BEGIN ATOMIC SELECT count(*) FROM deparse_join_a NATURAL LEFT JOIN deparse_join_b; END;
