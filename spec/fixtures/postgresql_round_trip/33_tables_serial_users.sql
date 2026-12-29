-- What uses the sequence of a serial key waits for its table. When the table needs that itself, the sequence stands on its own

CREATE TABLE wait_a_ring (id bigserial, next bigint, name regclass);
CREATE TABLE wait_b_ring (id bigserial, next bigint DEFAULT nextval('wait_a_ring_id_seq'), name regclass CHECK (name <> 'wait_a_ring_id_seq'::regclass));
ALTER TABLE wait_a_ring ALTER next SET DEFAULT nextval('wait_b_ring_id_seq'),
  ADD CHECK (name <> 'wait_b_ring_id_seq'::regclass), ADD EXCLUDE (id WITH =) WHERE (name <> 'wait_b_ring_id_seq'::regclass);
CREATE TABLE wait_a_ring_copy (LIKE wait_b_ring INCLUDING ALL);
CREATE TABLE wait_z_ring_copy (LIKE wait_a_ring INCLUDING ALL);
CREATE TABLE wait_a_ring_child (own bigserial) INHERITS (wait_b_ring);

-- A default that reads the sequence of its own table, through a body that the server looks into, and one it does not
CREATE TABLE wait_a_own (id bigserial, atomic bigint, text bigint, plpgsql bigint);
CREATE FUNCTION wait_atomic() RETURNS bigint LANGUAGE sql BEGIN ATOMIC SELECT nextval('wait_a_own_id_seq'); END;
CREATE FUNCTION wait_text() RETURNS bigint LANGUAGE sql AS 'SELECT nextval(''public.wait_a_own_id_seq'')';
CREATE FUNCTION wait_plpgsql() RETURNS bigint LANGUAGE plpgsql AS 'BEGIN RETURN nextval(''public.wait_a_own_id_seq''); END';
ALTER TABLE wait_a_own ALTER atomic SET DEFAULT wait_atomic(), ALTER text SET DEFAULT wait_text(), ALTER plpgsql SET DEFAULT wait_plpgsql();
CREATE MATERIALIZED VIEW wait_a_text_view AS SELECT wait_text() - wait_plpgsql() AS difference;

-- A function and a view stand between the two tables
CREATE TABLE wait_a_path (id bigserial, next bigint);
CREATE TABLE wait_b_path (id bigserial, next bigint);
CREATE VIEW wait_a_path_view AS SELECT last_value FROM wait_b_path_id_seq;
CREATE FUNCTION wait_a_path_last() RETURNS bigint LANGUAGE sql BEGIN ATOMIC SELECT last_value FROM wait_a_path_view; END;
CREATE FUNCTION wait_b_path_next(n bigint DEFAULT nextval('wait_a_path_id_seq')) RETURNS bigint LANGUAGE sql AS 'SELECT n';
ALTER TABLE wait_a_path ALTER next SET DEFAULT wait_a_path_last();
ALTER TABLE wait_b_path ALTER next SET DEFAULT wait_b_path_next();

-- Domains
CREATE TABLE wait_a_domain (id bigserial);
CREATE DOMAIN wait_number AS bigint DEFAULT nextval('wait_a_domain_id_seq');
CREATE DOMAIN wait_name AS regclass CHECK (VALUE <> 'wait_a_domain_id_seq'::regclass);
ALTER TABLE wait_a_domain ADD number wait_number, ADD name wait_name;

-- Partitions with sequences of their own, and trees that use each other's
CREATE TABLE wait_a_tree (id bigserial, kind text, next bigint) PARTITION BY LIST (kind);
CREATE TABLE wait_a_tree_first PARTITION OF wait_a_tree FOR VALUES IN ('first');
CREATE TABLE wait_a_tree_own (id bigserial, kind text, next bigint);
CREATE TABLE wait_b_tree (id bigserial, kind text, next bigint DEFAULT nextval('wait_a_tree_own_id_seq')) PARTITION BY LIST (kind);
CREATE TABLE wait_b_tree_first PARTITION OF wait_b_tree FOR VALUES IN ('first');
CREATE TABLE wait_b_tree_own (id bigserial, kind text, next bigint DEFAULT nextval('wait_a_tree_id_seq'));
ALTER TABLE wait_a_tree ATTACH PARTITION wait_a_tree_own FOR VALUES IN ('own');
ALTER TABLE wait_b_tree ATTACH PARTITION wait_b_tree_own FOR VALUES IN ('own');
ALTER TABLE wait_a_tree ALTER next SET DEFAULT nextval('wait_b_tree_id_seq');
ALTER TABLE wait_a_tree_own ALTER next SET DEFAULT nextval('wait_b_tree_own_id_seq');
CREATE TABLE wait_a_tree_detached PARTITION OF wait_b_tree FOR VALUES IN ('detached');
ALTER TABLE wait_b_tree DETACH PARTITION wait_a_tree_detached;

-- The other tables of a tree use the sequence of a partition: the parent, partitions that come before it, and each other
CREATE TABLE wait_c_tree_2020 (id bigserial, kind text, next bigint, name regclass, CHECK (name <> 'wait_c_tree_2020_id_seq'::regclass));
ALTER TABLE wait_c_tree_2020 ADD own boolean GENERATED ALWAYS AS (name = 'wait_c_tree_2020_id_seq'::regclass) STORED;
CREATE TABLE wait_c_tree (LIKE wait_c_tree_2020 INCLUDING ALL) PARTITION BY LIST (kind);
CREATE TABLE wait_c_tree_2019 (LIKE wait_c_tree_2020 INCLUDING ALL);
CREATE TABLE wait_c_tree_2021 (LIKE wait_c_tree_2020 INCLUDING ALL);
CREATE SEQUENCE wait_c_tree_2021_id_seq OWNED BY wait_c_tree_2021.id;
ALTER TABLE wait_c_tree_2021 ALTER id SET DEFAULT nextval('wait_c_tree_2021_id_seq'), ALTER next SET DEFAULT nextval('wait_c_tree_2020_id_seq');
ALTER TABLE wait_c_tree_2020 ALTER next SET DEFAULT nextval('wait_c_tree_2021_id_seq');
ALTER TABLE wait_c_tree ATTACH PARTITION wait_c_tree_2019 FOR VALUES IN ('2019');
ALTER TABLE wait_c_tree ATTACH PARTITION wait_c_tree_2020 FOR VALUES IN ('2020');
ALTER TABLE wait_c_tree ATTACH PARTITION wait_c_tree_2021 FOR VALUES IN ('2021');
CREATE TABLE wait_c_tree_nested PARTITION OF wait_c_tree FOR VALUES IN ('nested', 'other') PARTITION BY LIST (kind);
CREATE TABLE wait_c_tree_nested_own (LIKE wait_c_tree_2020 INCLUDING ALL);
CREATE SEQUENCE wait_c_tree_nested_own_id_seq OWNED BY wait_c_tree_nested_own.id;
ALTER TABLE wait_c_tree_nested_own ALTER id SET DEFAULT nextval('wait_c_tree_nested_own_id_seq');
ALTER TABLE wait_c_tree_nested ATTACH PARTITION wait_c_tree_nested_own FOR VALUES IN ('nested');
ALTER TABLE ONLY wait_c_tree ALTER next SET DEFAULT nextval('wait_c_tree_nested_own_id_seq');

-- Parents and children
CREATE TABLE wait_z_parent (id bigserial, next bigint);
CREATE TABLE wait_a_child (id bigserial) INHERITS (wait_z_parent);
CREATE TABLE wait_a_grandchild (extra bigserial) INHERITS (wait_a_child);
ALTER TABLE wait_z_parent ALTER next SET DEFAULT nextval('wait_a_grandchild_extra_seq');
ALTER TABLE wait_a_child ALTER next SET DEFAULT nextval('wait_z_parent_id_seq');

-- The type of a column and a generated column are no part that could be added later
CREATE TABLE wait_a_row (id bigserial);
CREATE TABLE wait_b_row (id bigserial, note text);
CREATE VIEW wait_a_row_view AS SELECT last_value FROM wait_a_row_id_seq;
CREATE VIEW wait_b_row_view AS SELECT last_value FROM wait_b_row_id_seq;
ALTER TABLE wait_a_row ADD last wait_b_row_view;
ALTER TABLE wait_b_row ADD last wait_a_row_view;
CREATE TABLE wait_a_generated (id bigserial, n bigint);
CREATE FUNCTION wait_is_own(n bigint) RETURNS boolean LANGUAGE sql IMMUTABLE BEGIN ATOMIC SELECT n <> 'wait_a_generated_id_seq'::regclass::oid::bigint; END;
ALTER TABLE wait_a_generated ADD own boolean GENERATED ALWAYS AS (wait_is_own(n)) STORED;

-- PostgreSQL 14 records in another way what a generated column uses
CREATE TABLE wait_z_named (id bigserial, number bigint GENERATED ALWAYS AS IDENTITY);
CREATE TABLE wait_a_names (name regclass, is_serial boolean GENERATED ALWAYS AS (name = 'wait_z_named_id_seq'::regclass) STORED);
CREATE TABLE wait_b_names (name regclass, is_identity boolean GENERATED ALWAYS AS (name = 'wait_z_named_number_seq'::regclass) STORED);
CREATE TABLE wait_c_names (name regclass, is_table boolean GENERATED ALWAYS AS (name = 'wait_z_named'::regclass) STORED);

-- The sequence that a table cannot create stands in front of all tables: nobody waits for it
CREATE TABLE wait_a_start (id bigserial, next bigint);
ALTER SEQUENCE wait_a_start_id_seq START 100;
CREATE TABLE wait_b_cache (id bigserial, next bigint DEFAULT nextval('wait_a_start_id_seq'));
ALTER SEQUENCE wait_b_cache_id_seq CACHE 20;
CREATE TABLE wait_c_renamed (id serial, next bigint DEFAULT nextval('wait_b_cache_id_seq'));
ALTER SEQUENCE wait_c_renamed_id_seq RENAME TO wait_c_other_seq;
CREATE TABLE wait_d_widened (id serial, next bigint DEFAULT nextval('wait_c_other_seq'));
ALTER TABLE wait_d_widened ALTER id TYPE bigint;
ALTER TABLE wait_a_start ALTER next SET DEFAULT nextval('wait_d_widened_id_seq');
