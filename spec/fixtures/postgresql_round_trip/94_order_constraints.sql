-- Constraints that were added when something already needed their table or domain: they come after that

-- An EXCLUDE constraint calls a function that takes a row of its own table, or reads a view on it
CREATE TABLE late_a_bookings (room integer, starts integer, ends integer, note text);
CREATE FUNCTION late_booking_span(late_a_bookings) RETURNS int4range LANGUAGE sql IMMUTABLE AS 'SELECT int4range($1.starts, $1.ends)';
CREATE VIEW late_a_rooms AS SELECT DISTINCT room FROM late_a_bookings;
CREATE FUNCTION late_room_known(integer) RETURNS boolean LANGUAGE sql IMMUTABLE BEGIN ATOMIC SELECT $1 IN (SELECT room FROM late_a_rooms); END;
ALTER TABLE late_a_bookings
  ADD CONSTRAINT late_a_overlap EXCLUDE USING gist (late_booking_span(late_a_bookings.*) WITH &&) WHERE (late_room_known(room)) DEFERRABLE INITIALLY DEFERRED,
  ADD CONSTRAINT late_z_room EXCLUDE USING btree (room WITH =) WHERE (note IS NULL),
  ADD CONSTRAINT late_a_self EXCLUDE USING btree (num_nulls(NULL::late_a_bookings) WITH =) WITH (fillfactor = 70);
ALTER TABLE late_a_bookings CLUSTER ON late_a_self;
COMMENT ON CONSTRAINT late_a_overlap ON late_a_bookings IS 'one booking at a time';

-- One that names a later table
CREATE TABLE late_z_named (id integer);
CREATE TABLE late_a_naming (id integer, CONSTRAINT late_a_naming_excl EXCLUDE USING btree (id WITH =) WHERE (id <> num_nulls(NULL::late_z_named)));

-- Of a partition and of one below it, with a function on a row of the partitioned table
CREATE TABLE late_a_parts (id integer, value integer) PARTITION BY RANGE (id);
CREATE TABLE late_a_parts_1 PARTITION OF late_a_parts FOR VALUES FROM (0) TO (10);
CREATE TABLE late_a_parts_2 (value integer, id integer) PARTITION BY RANGE (id);
CREATE TABLE late_a_parts_2_1 PARTITION OF late_a_parts_2 FOR VALUES FROM (10) TO (15);
ALTER TABLE late_a_parts ATTACH PARTITION late_a_parts_2 FOR VALUES FROM (10) TO (20);
CREATE FUNCTION late_part_value(late_a_parts) RETURNS integer LANGUAGE sql IMMUTABLE AS 'SELECT $1.value';
ALTER TABLE late_a_parts_1 ADD CONSTRAINT late_a_parts_1_excl EXCLUDE USING btree (late_part_value(ROW(id, value)::late_a_parts) WITH =);
ALTER TABLE late_a_parts_2_1 ADD CONSTRAINT late_a_parts_2_1_excl EXCLUDE USING btree (late_part_value(ROW(id, value)::late_a_parts) WITH =);

-- Of an inheritance parent whose function reads a child, and of the child itself, which does not inherit it
CREATE TABLE late_z_parent (id integer, value integer);
CREATE TABLE late_a_child (note text) INHERITS (late_z_parent);
CREATE FUNCTION late_child_limit(integer) RETURNS integer LANGUAGE sql IMMUTABLE BEGIN ATOMIC SELECT count(*)::integer + $1 FROM late_a_child; END;
ALTER TABLE late_z_parent ADD CONSTRAINT late_z_parent_excl EXCLUDE USING btree (late_child_limit(value) WITH =);
ALTER TABLE late_a_child ADD CONSTRAINT late_a_child_excl EXCLUDE USING btree (late_child_limit(id) WITH =);

-- A CHECK of a domain calls a function that reads a table with a column of the domain
CREATE DOMAIN late_a_country AS text CONSTRAINT late_length CHECK (length(VALUE) = 2);
CREATE TABLE late_countries (code late_a_country PRIMARY KEY);
CREATE FUNCTION late_country_known(text) RETURNS boolean LANGUAGE sql STABLE BEGIN ATOMIC SELECT $1 IN (SELECT code FROM late_countries); END;
ALTER DOMAIN late_a_country ADD CONSTRAINT late_known CHECK (late_country_known(VALUE));
ALTER DOMAIN late_a_country ADD CONSTRAINT late_known_not_valid CHECK (late_country_known(lower(VALUE))) NOT VALID;
COMMENT ON CONSTRAINT late_known ON DOMAIN late_a_country IS 'see late_countries';
CREATE TABLE late_addresses (id integer, country late_a_country);

-- One needs the domain itself: through a function, or through a composite type
CREATE DOMAIN late_a_level AS integer;
CREATE FUNCTION late_level_valid(late_a_level) RETURNS boolean LANGUAGE sql IMMUTABLE AS 'SELECT $1 > 0';
ALTER DOMAIN late_a_level ADD CONSTRAINT late_valid CHECK (VALUE IS NULL OR late_level_valid(VALUE));
CREATE DOMAIN late_a_bound AS integer;
CREATE TYPE late_a_bounds AS (low late_a_bound, high late_a_bound);
ALTER DOMAIN late_a_bound ADD CONSTRAINT late_composite CHECK (num_nulls(NULL::late_a_bounds) = 1);

-- Indexes and statistics of a materialized view call a function that takes a row of it. The one on a column stays with the view
CREATE MATERIALIZED VIEW late_a_totals AS SELECT 1 AS id, 2 AS amount;
CREATE FUNCTION late_total_label(late_a_totals) RETURNS integer LANGUAGE sql IMMUTABLE AS 'SELECT $1.id + $1.amount';
CREATE INDEX late_a_totals_label ON late_a_totals (late_total_label(late_a_totals.*));
CREATE INDEX late_z_totals_id ON late_a_totals (id);
CREATE INDEX late_b_totals_own_row ON late_a_totals (num_nulls(NULL::late_a_totals));
CREATE STATISTICS late_a_totals_statistics ON id, (late_total_label(ROW(id, amount)::late_a_totals)) FROM late_a_totals;
ALTER MATERIALIZED VIEW late_a_totals CLUSTER ON late_a_totals_label;
COMMENT ON INDEX late_a_totals_label IS 'needs a row';

-- Creating a materialized view with a row runs the functions of its index and of a domain check. Their bodies read a later one
CREATE MATERIALIZED VIEW late_z_opaque AS SELECT 1 AS n;
CREATE FUNCTION late_opaque_total(integer) RETURNS bigint LANGUAGE sql IMMUTABLE AS 'SELECT count(*) + $1 FROM public.late_z_opaque';
CREATE MATERIALIZED VIEW late_a_opaque_index AS SELECT 1 AS n;
CREATE INDEX late_a_opaque_index_total ON late_a_opaque_index (late_opaque_total(n));
CREATE DOMAIN late_a_opaque_domain AS integer CHECK (late_opaque_total(VALUE) > 0);
CREATE MATERIALIZED VIEW late_a_opaque_check AS SELECT 1::late_a_opaque_domain AS n;

-- A generated column uses the row type of a view
CREATE VIEW late_z_row AS SELECT 1 AS n;
CREATE TABLE late_a_generated (id integer, nulls integer GENERATED ALWAYS AS (num_nulls(NULL::late_z_row)) STORED);

-- The DEFAULT of a domain calls a function that returns the domain, or reads a table with a column of it
CREATE DOMAIN late_a_number AS integer;
CREATE FUNCTION late_next_number() RETURNS late_a_number LANGUAGE sql AS 'SELECT 1';
ALTER DOMAIN late_a_number SET DEFAULT late_next_number();
CREATE DOMAIN late_a_serial AS integer NOT NULL CONSTRAINT late_positive CHECK (VALUE > 0);
CREATE TABLE late_serials (id late_a_serial);
CREATE FUNCTION late_next_serial() RETURNS integer LANGUAGE sql BEGIN ATOMIC SELECT count(*)::integer + 1 FROM late_serials; END;
ALTER DOMAIN late_a_serial SET DEFAULT late_next_serial();

-- NOT VALID is all that the server accepts with a column of an array of the domain
CREATE DOMAIN late_a_listed AS integer;
CREATE TABLE late_lists (list late_a_listed[]);
CREATE FUNCTION late_few_lists(integer) RETURNS boolean LANGUAGE sql BEGIN ATOMIC SELECT count(*) < 10 + $1 FROM late_lists; END;
ALTER DOMAIN late_a_listed ADD CONSTRAINT late_few CHECK (late_few_lists(VALUE)) NOT VALID;

-- With an array or a composite type of the domain, the server only accepts the check before the table exists
CREATE DOMAIN late_b_code AS integer;
CREATE TABLE late_codes (code late_b_code);
CREATE FUNCTION late_code_known(integer) RETURNS boolean LANGUAGE sql BEGIN ATOMIC SELECT count(*) >= 0 OR $1 > 0 FROM late_codes; END;
ALTER DOMAIN late_b_code ADD CONSTRAINT late_z_known CHECK (late_code_known(VALUE));
ALTER DOMAIN late_b_code ADD CONSTRAINT late_a_known CHECK (late_code_known(VALUE) OR VALUE > 3);
CREATE DOMAIN late_a_code AS late_b_code CHECK (late_code_known(VALUE));
CREATE TYPE late_a_code_pair AS (first late_b_code, second late_b_code);
CREATE TABLE late_a_code_lists (codes late_b_code[], pair late_a_code_pair, code late_a_code);
