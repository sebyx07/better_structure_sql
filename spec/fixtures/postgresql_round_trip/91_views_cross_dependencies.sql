-- Tables, types, indexes and functions that need each other: neither "functions, then tables" nor name order loads them

-- A table definition calls a function that reads another table, or a sequence
CREATE TABLE cross_z_settings (key text, value integer);
CREATE SEQUENCE cross_ticket_seq;
CREATE FUNCTION cross_setting() RETURNS integer LANGUAGE sql STABLE
  BEGIN ATOMIC SELECT max(value) FROM cross_z_settings; END;
CREATE FUNCTION cross_allowed(integer) RETURNS boolean LANGUAGE sql IMMUTABLE
  BEGIN ATOMIC SELECT $1 < max(value) FROM cross_z_settings; END;
CREATE FUNCTION cross_next_ticket() RETURNS bigint LANGUAGE sql BEGIN ATOMIC SELECT nextval('cross_ticket_seq'); END;
CREATE TABLE cross_a_defaults (
  id bigint DEFAULT cross_next_ticket(),
  setting integer DEFAULT cross_setting(),
  CONSTRAINT cross_a_allowed CHECK (cross_allowed(setting))
);

-- The row type of a table, as a column, in a generated column, in a partition key and inside a composite type
CREATE TABLE cross_z_pair (a integer, b integer);
CREATE FUNCTION cross_pair_sum(cross_z_pair) RETURNS integer LANGUAGE sql IMMUTABLE AS 'SELECT $1.a + $1.b';
CREATE TABLE cross_a_generated (pair cross_z_pair, pairs cross_z_pair[], total integer GENERATED ALWAYS AS (cross_pair_sum(pair)) STORED);
CREATE TABLE cross_a_partitioned (pair cross_z_pair) PARTITION BY RANGE (cross_pair_sum(pair));
CREATE TABLE cross_a_partitioned_low PARTITION OF cross_a_partitioned FOR VALUES FROM (0) TO (10);
CREATE TYPE cross_a_holder AS (pair cross_z_pair, note text);
CREATE FUNCTION cross_holder_note(cross_a_holder) RETURNS text LANGUAGE sql IMMUTABLE AS 'SELECT $1.note';
CREATE VIEW cross_a_holders AS SELECT ROW(p, 'x')::cross_a_holder AS holder FROM cross_z_pair p;

-- A default, a check, an index and a statistics object calling a function that needs the table itself
CREATE TABLE cross_self (a integer, b integer);
CREATE FUNCTION cross_self_next() RETURNS integer LANGUAGE sql BEGIN ATOMIC SELECT max(a) + 1 FROM cross_self; END;
CREATE FUNCTION cross_self_valid(cross_self) RETURNS boolean LANGUAGE sql IMMUTABLE AS 'SELECT $1.a > $1.b';
CREATE FUNCTION cross_self_sum(cross_self) RETURNS integer LANGUAGE sql IMMUTABLE AS 'SELECT $1.a + $1.b';
ALTER TABLE cross_self ALTER COLUMN a SET DEFAULT cross_self_next();
ALTER TABLE cross_self ADD CONSTRAINT cross_self_valid CHECK (cross_self_valid(cross_self.*));
CREATE INDEX cross_self_sum ON cross_self (cross_self_sum(cross_self.*));
CREATE STATISTICS cross_self_statistics ON a, (cross_self_sum(ROW(a, b)::cross_self)) FROM cross_self;

-- The row type of a view
CREATE VIEW cross_z_view AS SELECT a FROM cross_self;
CREATE FUNCTION cross_a_from_view() RETURNS SETOF cross_z_view LANGUAGE sql STABLE AS 'SELECT * FROM cross_z_view';
CREATE TYPE cross_a_view_row AS (one cross_z_view);

-- Defaults and checks of partitions whose function reads a partition
CREATE TABLE cross_family_parts (id integer, value integer) PARTITION BY LIST (id);
CREATE TABLE cross_family_parts_1 PARTITION OF cross_family_parts FOR VALUES IN (1);
CREATE TABLE cross_family_parts_2 (value integer, id integer);
ALTER TABLE cross_family_parts ATTACH PARTITION cross_family_parts_2 FOR VALUES IN (2);
CREATE FUNCTION cross_family_parts_next() RETURNS integer LANGUAGE sql BEGIN ATOMIC SELECT max(value) FROM cross_family_parts_1; END;
CREATE FUNCTION cross_family_parts_valid(integer) RETURNS boolean LANGUAGE sql IMMUTABLE
  BEGIN ATOMIC SELECT $1 >= count(*) FROM cross_family_parts_1; END;
ALTER TABLE cross_family_parts_1 ALTER COLUMN value SET DEFAULT cross_family_parts_next();
ALTER TABLE cross_family_parts_2 ALTER COLUMN value SET DEFAULT 7;
ALTER TABLE cross_family_parts_1 ADD CONSTRAINT cross_family_parts_1_valid CHECK (cross_family_parts_valid(value));
ALTER TABLE cross_family_parts ADD CONSTRAINT cross_family_parts_valid CHECK (cross_family_parts_valid(id));

-- A default of an inheritance parent whose function reads a child, and children with a default of their own or none
CREATE TABLE cross_family_parent (id integer, value integer);
CREATE TABLE cross_family_child (note text) INHERITS (cross_family_parent);
CREATE TABLE cross_family_a_grandchild () INHERITS (cross_family_child);
CREATE TABLE cross_family_a_same () INHERITS (cross_family_parent);
CREATE TABLE cross_family_a_none () INHERITS (cross_family_parent);
CREATE FUNCTION cross_family_next() RETURNS integer LANGUAGE sql BEGIN ATOMIC SELECT max(value) FROM cross_family_a_grandchild; END;
ALTER TABLE cross_family_parent ALTER COLUMN value SET DEFAULT cross_family_next();
ALTER TABLE cross_family_child ALTER COLUMN value SET DEFAULT 7;
ALTER TABLE cross_family_a_grandchild ALTER COLUMN value SET DEFAULT cross_family_next() + 1;
ALTER TABLE cross_family_a_none ALTER COLUMN value DROP DEFAULT;
-- A default and a check that name a relation as a constant: a later table, a view, the table itself
CREATE TABLE cross_z_named (id integer);
CREATE SEQUENCE cross_named_seq;
CREATE TABLE cross_a_regclass (
  source regclass DEFAULT 'cross_z_named'::regclass,
  counter regclass DEFAULT 'cross_named_seq'::regclass,
  CONSTRAINT cross_a_not_view CHECK (source <> 'cross_z_view'::regclass)
);
ALTER TABLE cross_a_regclass ADD own regclass DEFAULT 'cross_a_regclass'::regclass;

-- Materialized views run their functions when they are created, and PostgreSQL does not know what a body given as text needs
CREATE MATERIALIZED VIEW "cross z ""Quoted" AS SELECT 1 AS n;
CREATE FUNCTION cross_z_atomic() RETURNS bigint LANGUAGE sql STABLE BEGIN ATOMIC SELECT count(*) FROM cross_z_named; END;
CREATE TYPE cross_z_named_row AS (one cross_z_named);
CREATE FUNCTION cross_text() RETURNS bigint LANGUAGE sql STABLE
  AS 'SELECT public.cross_z_atomic() + num_nulls(NULL::public.cross_z_named_row) + count(*) FROM public."cross z ""Quoted", public.Cross_Z_View';
CREATE MATERIALIZED VIEW cross_a_text AS SELECT cross_text() AS n;
