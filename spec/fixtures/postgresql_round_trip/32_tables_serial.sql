-- Keys whose sequence is the one PostgreSQL creates for bigserial, serial and smallserial, and what makes it another one:
-- one table per condition of Postgresql::Sequences

CREATE TABLE serial_plain (id bigserial PRIMARY KEY, mid serial, small smallserial, note text);
COMMENT ON SEQUENCE serial_plain_id_seq IS 'does not matter';
CREATE TABLE "serial Quoted" ("The id" bigserial, "it's" serial);
CREATE UNLOGGED TABLE serial_unlogged (id bigserial);

CREATE TABLE serial_nullable (id bigserial);
ALTER TABLE serial_nullable ALTER id DROP NOT NULL;
CREATE TABLE serial_before_rename (id bigserial);
ALTER TABLE serial_before_rename RENAME TO serial_renamed;
CREATE TABLE serial_renamed_column (before bigserial);
ALTER TABLE serial_renamed_column RENAME before TO after;
CREATE TABLE serial_renamed_sequence (id bigserial);
ALTER SEQUENCE serial_renamed_sequence_id_seq RENAME TO serial_other_name;

CREATE TABLE serial_start (id bigserial);
ALTER SEQUENCE serial_start_id_seq START 100;
CREATE TABLE serial_increment (id bigserial);
ALTER SEQUENCE serial_increment_id_seq INCREMENT 2;
CREATE TABLE serial_minimum (id bigserial);
ALTER SEQUENCE serial_minimum_id_seq MINVALUE -5;
CREATE TABLE serial_maximum (id bigserial);
ALTER SEQUENCE serial_maximum_id_seq MAXVALUE 1000;
CREATE TABLE serial_cache (id bigserial);
ALTER SEQUENCE serial_cache_id_seq CACHE 20;
CREATE TABLE serial_cycle (id bigserial);
ALTER SEQUENCE serial_cycle_id_seq CYCLE;
-- As after change_column :id, :bigint in Rails: the column is wider than its sequence
CREATE TABLE serial_widened (id serial);
ALTER TABLE serial_widened ALTER id TYPE bigint;
CREATE DOMAIN serial_number AS bigint;
CREATE TABLE serial_domain (id bigserial);
ALTER TABLE serial_domain ALTER id TYPE serial_number;

CREATE TABLE serial_no_owner (id bigserial);
ALTER SEQUENCE serial_no_owner_id_seq OWNED BY NONE;
CREATE TABLE serial_other_owner (id bigserial, other bigint);
ALTER SEQUENCE serial_other_owner_id_seq OWNED BY serial_other_owner.other;
-- A column can own more sequences than the one it uses
CREATE TABLE serial_two_owned (id bigserial);
CREATE SEQUENCE serial_a_second OWNED BY serial_two_owned.id;
CREATE SEQUENCE serial_z_second OWNED BY serial_two_owned.id;
CREATE TABLE serial_no_default (id bigserial);
ALTER TABLE serial_no_default ALTER id DROP DEFAULT;
CREATE TABLE serial_other_default (id bigserial);
ALTER TABLE serial_other_default ALTER id SET DEFAULT nextval('serial_other_default_id_seq') + 1;

-- Somebody else uses the sequence. The names sort before the table that owns it
CREATE TABLE serial_shared (id bigserial);
CREATE TABLE serial_a_second_user (id bigint DEFAULT nextval('serial_shared_id_seq'));
CREATE TABLE serial_same_table (id bigserial, other bigint DEFAULT nextval('serial_same_table_id_seq'));
CREATE TABLE serial_checked (id bigserial);
CREATE TABLE serial_a_check (name regclass CHECK (name <> 'serial_checked_id_seq'::regclass));
CREATE TABLE serial_viewed (id bigserial);
CREATE VIEW serial_a_view AS SELECT last_value FROM serial_viewed_id_seq;
CREATE TABLE serial_called (id bigserial);
CREATE FUNCTION serial_a_function() RETURNS bigint LANGUAGE sql BEGIN ATOMIC SELECT nextval('serial_called_id_seq'); END;
CREATE TABLE serial_a_caller (id bigint DEFAULT serial_a_function());
CREATE TABLE serial_z_original (id bigserial, note text);
CREATE TABLE serial_a_copy (LIKE serial_z_original INCLUDING ALL);

-- Users that come after the tables, or that the dump does not contain, change nothing
CREATE TABLE serial_later_users (id bigserial, name regclass);
CREATE POLICY serial_policy ON serial_later_users USING (name <> 'serial_later_users_id_seq'::regclass);
CREATE RULE serial_rule AS ON DELETE TO serial_later_users DO ALSO SELECT nextval('serial_later_users_id_seq');
CREATE TRIGGER serial_trigger BEFORE UPDATE ON serial_later_users FOR EACH ROW
  WHEN (OLD.name <> 'serial_later_users_id_seq'::regclass) EXECUTE FUNCTION suppress_redundant_updates_trigger();
CREATE INDEX serial_a_index ON serial_later_users (id) WHERE name <> 'serial_later_users_id_seq'::regclass;
CREATE STATISTICS serial_a_statistics ON (name = 'serial_later_users_id_seq'::regclass), id FROM serial_later_users;
CREATE SCHEMA serial_elsewhere;
CREATE TABLE serial_elsewhere.serial_plain (LIKE serial_plain INCLUDING ALL);
CREATE FOREIGN DATA WRAPPER serial_wrapper;
CREATE SERVER serial_server FOREIGN DATA WRAPPER serial_wrapper;
CREATE FOREIGN TABLE serial_a_foreign (id bigint DEFAULT nextval('serial_plain_id_seq')) SERVER serial_server;

-- Partitions and children use the sequence of their parent, or have one of their own
CREATE TABLE serial_parts (id bigserial, kind text NOT NULL, PRIMARY KEY (id, kind)) PARTITION BY LIST (kind);
CREATE TABLE serial_a_part PARTITION OF serial_parts FOR VALUES IN ('a') PARTITION BY LIST (kind);
CREATE TABLE serial_a_part_nested PARTITION OF serial_a_part FOR VALUES IN ('a');
CREATE TABLE serial_part_order (kind text NOT NULL, id bigint NOT NULL DEFAULT nextval('serial_parts_id_seq'));
ALTER TABLE serial_parts ATTACH PARTITION serial_part_order FOR VALUES IN ('order');
CREATE TABLE serial_part_own (id bigserial, kind text NOT NULL);
ALTER TABLE serial_parts ATTACH PARTITION serial_part_own FOR VALUES IN ('own');
CREATE TABLE serial_other_parts (id bigserial, kind text) PARTITION BY LIST (kind);
CREATE TABLE serial_a_detached_part PARTITION OF serial_other_parts FOR VALUES IN ('detached');
ALTER TABLE serial_other_parts DETACH PARTITION serial_a_detached_part;
CREATE TABLE serial_family (id bigserial, note text);
CREATE TABLE serial_a_child (extra bigserial) INHERITS (serial_family);
CREATE TABLE serial_a_grandchild () INHERITS (serial_a_child);
CREATE TABLE serial_a_listed (id bigserial) INHERITS (serial_family);
CREATE TABLE serial_an_altered_child () INHERITS (serial_family);
CREATE SEQUENCE serial_an_altered_child_id_seq OWNED BY serial_an_altered_child.id;
ALTER TABLE serial_an_altered_child ALTER id SET DEFAULT nextval('serial_an_altered_child_id_seq');
CREATE TYPE serial_type AS (id bigint, note text);
CREATE TABLE serial_typed OF serial_type (id NOT NULL);
CREATE SEQUENCE serial_typed_id_seq OWNED BY serial_typed.id;
ALTER TABLE serial_typed ALTER id SET DEFAULT nextval('serial_typed_id_seq');

-- Names cut to 63 bytes, the same text for both tables, and a name that was taken when the table was created
CREATE TABLE serial_table_with_a_name_long_enough_to_be_cut_2 (a_column_name_that_is_long_too bigserial);
CREATE TABLE serial_table_with_a_name_long_enough_to_be_cut_1 (a_column_name_that_is_long_too bigserial);
CREATE TABLE "serial_ééééééééééééééééééééééééééé" ("ïïïïïïïïïïïïïïïïïïï" bigserial);
CREATE TABLE serial_taken_id_seq (note text);
CREATE TABLE serial_taken (id bigserial);
CREATE SEQUENCE serial_freed_id_seq;
CREATE TABLE serial_freed (id bigserial);
DROP SEQUENCE serial_freed_id_seq;
