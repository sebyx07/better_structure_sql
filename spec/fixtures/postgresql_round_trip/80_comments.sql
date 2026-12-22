-- A comment on every kind of object the dump creates. Tables, columns, indexes, views and
-- routines are also covered by 10_base.sql; collations, text search, rules and policies by their own files.

CREATE TYPE comments_mood AS ENUM ('happy', 'sad');
CREATE TYPE comments_pair AS (a integer, "the b" text);
CREATE TYPE comments_span AS RANGE (subtype = float8);
CREATE DOMAIN "comments ""Email""" AS text CONSTRAINT "has @" CHECK (VALUE ~ '@');
COMMENT ON TYPE comments_mood IS 'enum';
COMMENT ON TYPE comments_pair IS 'composite';
COMMENT ON COLUMN comments_pair."the b" IS 'attribute';
COMMENT ON TYPE comments_span IS 'range';
COMMENT ON DOMAIN "comments ""Email""" IS 'domain';
COMMENT ON CONSTRAINT "has @" ON DOMAIN "comments ""Email""" IS 'domain constraint';

CREATE TABLE comments_parent (
  id serial PRIMARY KEY,
  number bigint GENERATED ALWAYS AS IDENTITY,
  code text CONSTRAINT comments_code_key UNIQUE,
  room integer CONSTRAINT comments_room_positive CHECK (room > 0),
  during tsrange,
  CONSTRAINT comments_no_overlap EXCLUDE USING gist (during WITH &&)
);
CREATE TABLE "comments ""child""" (id integer, "a.b" integer);
ALTER TABLE "comments ""child""" ADD CONSTRAINT "comments fk" FOREIGN KEY ("a.b") REFERENCES comments_parent (id);
CREATE INDEX "comments ""index""" ON "comments ""child""" ("a.b");
COMMENT ON SEQUENCE comments_parent_id_seq IS 'serial sequence';
COMMENT ON SEQUENCE comments_parent_number_seq IS 'identity sequence';
COMMENT ON CONSTRAINT comments_parent_pkey ON comments_parent IS 'primary key';
COMMENT ON INDEX comments_parent_pkey IS 'index of the primary key';
COMMENT ON CONSTRAINT comments_code_key ON comments_parent IS 'unique';
COMMENT ON CONSTRAINT comments_room_positive ON comments_parent IS 'check';
COMMENT ON CONSTRAINT comments_no_overlap ON comments_parent IS 'exclusion';
COMMENT ON CONSTRAINT "comments fk" ON "comments ""child""" IS 'foreign key';
COMMENT ON TABLE "comments ""child""" IS 'quoted table';
COMMENT ON COLUMN "comments ""child"""."a.b" IS 'quoted column';
COMMENT ON INDEX "comments ""index""" IS 'quoted index';
CREATE SEQUENCE comments_seq;
COMMENT ON SEQUENCE comments_seq IS 'standalone sequence';

-- Text that looks like SQL, or that a line-based tool would change
COMMENT ON TABLE comments_parent IS 'It''s C:\new\t\\ 100% {"a": 1}; $$ $body$ /* open
-- Tables
--
  indented, with trailing blanks   


after two empty lines
INSERT INTO nothing VALUES (1);
';
COMMENT ON COLUMN comments_parent.code IS '-- not a comment';
COMMENT ON COLUMN comments_parent.room IS E'tab\there, carriage\r\nreturn, ünï©ode ✓';

CREATE TABLE comments_partitioned (id integer, day date, PRIMARY KEY (id, day)) PARTITION BY RANGE (day);
CREATE TABLE comments_2025 PARTITION OF comments_partitioned FOR VALUES FROM ('2025-01-01') TO ('2026-01-01');
CREATE INDEX comments_by_day ON comments_partitioned (day);
COMMENT ON TABLE comments_partitioned IS 'partitioned';
COMMENT ON TABLE comments_2025 IS 'partition';
COMMENT ON COLUMN comments_2025.day IS 'partition column';
COMMENT ON CONSTRAINT comments_2025_pkey ON comments_2025 IS 'partition primary key';
COMMENT ON INDEX comments_2025_day_idx IS 'partition index';

CREATE FUNCTION comments_touch() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN NEW; END $$;
CREATE TRIGGER "comments ""touch""" BEFORE INSERT ON comments_partitioned FOR EACH ROW EXECUTE FUNCTION comments_touch();
CREATE CONSTRAINT TRIGGER comments_deferred AFTER INSERT ON comments_parent
  DEFERRABLE FOR EACH ROW EXECUTE FUNCTION comments_touch();
COMMENT ON TRIGGER "comments ""touch""" ON comments_partitioned IS 'trigger';
COMMENT ON TRIGGER "comments ""touch""" ON comments_2025 IS 'trigger of a partition';
COMMENT ON TRIGGER comments_deferred ON comments_parent IS 'constraint trigger';
COMMENT ON CONSTRAINT comments_deferred ON comments_parent IS 'constraint of a trigger';

CREATE VIEW comments_view AS SELECT id, code FROM comments_parent;
CREATE MATERIALIZED VIEW comments_matview AS SELECT id, code FROM comments_parent;
CREATE INDEX comments_matview_code ON comments_matview (code);
COMMENT ON VIEW comments_view IS 'view';
COMMENT ON COLUMN comments_view.code IS 'view column';
COMMENT ON MATERIALIZED VIEW comments_matview IS 'materialized view';
COMMENT ON COLUMN comments_matview.code IS 'materialized view column';
COMMENT ON INDEX comments_matview_code IS 'materialized view index';

-- Signatures: argument names, modes, defaults and types of another schema
CREATE FUNCTION "comments F"(a information_schema.sql_identifier, "the b" text DEFAULT ',)', OUT c integer, VARIADIC d integer[] DEFAULT '{}')
  LANGUAGE sql AS 'SELECT 1';
CREATE FUNCTION comments_rows(a integer DEFAULT 1) RETURNS TABLE (x integer) LANGUAGE sql AS 'SELECT 1';
CREATE PROCEDURE comments_reset(a integer, INOUT b integer) LANGUAGE plpgsql AS 'BEGIN END';
CREATE AGGREGATE comments_count(*) (SFUNC = int8inc, STYPE = int8, INITCOND = '0');
CREATE AGGREGATE comments_total(integer) (SFUNC = int4pl, STYPE = integer);
CREATE AGGREGATE comments_pick(float8 ORDER BY anyelement)
  (SFUNC = ordered_set_transition, STYPE = internal, FINALFUNC = percentile_disc_final, FINALFUNC_EXTRA);
COMMENT ON FUNCTION "comments F"(information_schema.sql_identifier, text, integer[]) IS 'function';
COMMENT ON FUNCTION comments_rows(integer) IS 'table function';
COMMENT ON PROCEDURE comments_reset(integer, integer) IS 'procedure';
COMMENT ON AGGREGATE comments_count(*) IS 'aggregate without arguments';
COMMENT ON AGGREGATE comments_total(integer) IS 'aggregate';
COMMENT ON AGGREGATE comments_pick(float8 ORDER BY anyelement) IS 'ordered-set aggregate';

-- Named like something in pg_catalog, where PostgreSQL looks a bare name up first
CREATE FUNCTION public.btrim(a text) RETURNS text LANGUAGE sql AS 'SELECT $1';
CREATE AGGREGATE public.bit_xor(integer) (SFUNC = int4larger, STYPE = integer);
CREATE TYPE public.lseg AS (x integer);
CREATE DOMAIN public.macaddr8 AS text CONSTRAINT comments_not_blank CHECK (VALUE <> '');
COMMENT ON FUNCTION public.btrim(text) IS 'not the built-in function';
COMMENT ON AGGREGATE public.bit_xor(integer) IS 'not the built-in aggregate';
COMMENT ON TYPE public.lseg IS 'not the built-in type';
COMMENT ON COLUMN public.lseg.x IS 'attribute of a type named like a built-in one';
COMMENT ON DOMAIN public.macaddr8 IS 'not the built-in type either';
COMMENT ON CONSTRAINT comments_not_blank ON DOMAIN public.macaddr8 IS 'its constraint';
