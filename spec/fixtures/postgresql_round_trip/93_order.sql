-- What only another definition tells about the order: the default of a view, the sequence of an identity column,
-- and what a materialized view reads through functions whose body is a string

-- A column default of a view that calls a function reading the view, and one that names the view itself
CREATE TABLE order_items (id integer, note text);
CREATE VIEW order_a_view AS SELECT id, note FROM order_items;
CREATE FUNCTION order_view_count() RETURNS bigint LANGUAGE sql STABLE BEGIN ATOMIC SELECT count(*) FROM order_a_view; END;
ALTER VIEW order_a_view ALTER COLUMN id SET DEFAULT order_view_count();
ALTER VIEW order_a_view ALTER COLUMN note SET DEFAULT 'order_a_view'::regclass::text;

-- The sequence of an identity column comes with its table
CREATE TABLE order_z_identity (id integer GENERATED ALWAYS AS IDENTITY, own bigint);
ALTER TABLE order_z_identity ALTER COLUMN own SET DEFAULT nextval('order_z_identity_id_seq');
CREATE TABLE order_a_ticket (id bigint DEFAULT nextval('order_z_identity_id_seq'));

-- Tables that need a materialized view, whose function reads later tables and a partition
CREATE TABLE order_z_source (id integer);
CREATE TABLE order_z_parts (id integer) PARTITION BY RANGE (id);
CREATE TABLE order_part PARTITION OF order_z_parts DEFAULT;
CREATE FUNCTION order_source_count() RETURNS bigint LANGUAGE plpgsql STABLE
  AS 'BEGIN RETURN (SELECT count(*) FROM public.order_z_source, public.order_part); END';
CREATE MATERIALIZED VIEW order_needed_early AS SELECT order_source_count() AS n;
CREATE TABLE order_a_row (one order_needed_early);
CREATE TABLE order_a_name (name regclass DEFAULT 'order_needed_early'::regclass);

-- A name in a comment is not read
CREATE FUNCTION order_commented() RETURNS text LANGUAGE sql STABLE AS $$
  SELECT '/* ' -- order_z_commenting reads this
  /* and so does /* nested */ order_z_commenting */ || '--'
$$;
CREATE MATERIALIZED VIEW order_a_commented AS SELECT order_commented() AS n;
CREATE FUNCTION order_commenting() RETURNS bigint LANGUAGE sql STABLE AS 'SELECT count(*) FROM public.order_a_commented';
CREATE MATERIALIZED VIEW order_z_commenting AS SELECT order_commenting() AS n;

-- A "$" inside a name
CREATE MATERIALIZED VIEW order_z$dollar AS SELECT 1 AS n;
CREATE FUNCTION order_dollar() RETURNS bigint LANGUAGE sql STABLE AS 'SELECT count(*) FROM public.order_z$dollar';
CREATE MATERIALIZED VIEW order_a_dollar AS SELECT order_dollar() AS n;

-- The multirange type that PostgreSQL creates with a range can have a comment of its own
CREATE TYPE order_span AS RANGE (subtype = date);
COMMENT ON TYPE order_span_multirange IS 'several spans';
