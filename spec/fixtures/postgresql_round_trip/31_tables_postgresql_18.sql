-- requires server_version_num >= 180000
-- Named, NOT VALID and NO INHERIT not-null constraints, NOT ENFORCED checks, virtual columns, temporal keys.

CREATE TABLE tables_v18_not_null (
  plain integer NOT NULL,
  named integer CONSTRAINT "tables_v18 Named" NOT NULL DEFAULT 4,
  alone integer CONSTRAINT tables_v18_alone NOT NULL NO INHERIT,
  alone_default_name integer NOT NULL NO INHERIT,
  pending integer,
  b integer
);
ALTER TABLE tables_v18_not_null ADD CONSTRAINT tables_v18_pending NOT NULL pending NOT VALID;
CREATE TABLE tables_v18_not_null_child () INHERITS (tables_v18_not_null);
ALTER TABLE tables_v18_not_null_child ALTER plain SET NOT NULL, ALTER b SET NOT NULL;
CREATE TABLE tables_v18_not_null_named_child (CONSTRAINT tables_v18_own_plain NOT NULL plain, CONSTRAINT tables_v18_own_b NOT NULL b)
  INHERITS (tables_v18_not_null);

-- A column listed again for its default only: the constraint stays the one of the parent
CREATE TABLE tables_v18_listed (plain integer DEFAULT 5) INHERITS (tables_v18_not_null);
CREATE TABLE tables_v18_listed_child () INHERITS (tables_v18_listed);

CREATE TABLE tables_v18_renamed_before (id integer PRIMARY KEY);
ALTER TABLE tables_v18_renamed_before RENAME TO tables_v18_renamed;

-- LIKE copies constraint names, so the generated name of the original is taken when the copy is loaded first
CREATE TABLE tables_v18_original (x bigint NOT NULL);
CREATE TABLE tables_v18_a_copy (LIKE tables_v18_original INCLUDING ALL);

-- Generated names PostgreSQL shortens to 63 bytes are not custom names
CREATE TABLE tables_v18_table_with_a_really_long_name (a_column_name_that_is_long_enough_to_shorten integer NOT NULL);

CREATE TABLE tables_v18_parts (id integer NOT NULL, kind text CONSTRAINT tables_v18_parts_kind NOT NULL, late integer) PARTITION BY LIST (kind);
CREATE TABLE tables_v18_parts_plain PARTITION OF tables_v18_parts FOR VALUES IN ('plain');
CREATE TABLE tables_v18_parts_attached (id integer NOT NULL, kind text NOT NULL, late integer);
ALTER TABLE tables_v18_parts ATTACH PARTITION tables_v18_parts_attached FOR VALUES IN ('attached');
CREATE TABLE tables_v18_parts_named (id integer CONSTRAINT tables_v18_own_id NOT NULL, kind text NOT NULL, late integer);
ALTER TABLE tables_v18_parts ATTACH PARTITION tables_v18_parts_named FOR VALUES IN ('named');
ALTER TABLE tables_v18_parts ADD CONSTRAINT tables_v18_parts_late NOT NULL late NOT VALID;

-- A table became the first partition of its successor. PARTITION OF would give the constraint of its key column a new name
CREATE TABLE tables_v18_first (id bigint NOT NULL, kind text, PRIMARY KEY (id));
CREATE TABLE tables_v18_successor (LIKE tables_v18_first) PARTITION BY LIST (kind);
ALTER TABLE tables_v18_successor ATTACH PARTITION tables_v18_first FOR VALUES IN ('first');

-- A parent and a partition whose generated names are shortened to the same text
CREATE TABLE tables_v18_parts_of_a_table_with_a_really_long_name_1 (first_column integer NOT NULL, second_column integer) PARTITION BY LIST (second_column);
CREATE TABLE tables_v18_parts_of_a_table_with_a_really_long_name_2
  PARTITION OF tables_v18_parts_of_a_table_with_a_really_long_name_1 (second_column DEFAULT 5) FOR VALUES IN (1);

CREATE TABLE tables_v18_not_enforced (n integer, CONSTRAINT tables_v18_soft CHECK (n > 0) NOT ENFORCED);
CREATE TABLE tables_v18_not_enforced_child () INHERITS (tables_v18_not_enforced);
CREATE TABLE tables_v18_virtual (n integer, twice integer GENERATED ALWAYS AS (n * 2) VIRTUAL, thrice integer GENERATED ALWAYS AS (n * 3) STORED);

CREATE TABLE tables_v18_temporal (
  id integer, valid_at daterange, slot integer,
  CONSTRAINT tables_v18_temporal_pkey PRIMARY KEY (id, valid_at WITHOUT OVERLAPS),
  CONSTRAINT tables_v18_temporal_slot UNIQUE (slot, valid_at WITHOUT OVERLAPS)
);

-- Keys, whose NOT NULL is a constraint: a serial has one with the generated name, which children inherit
CREATE TABLE serial_v18_named (id bigserial CONSTRAINT "serial_v18 Named" NOT NULL PRIMARY KEY);
CREATE TABLE serial_v18_before_rename (id bigserial);
ALTER TABLE serial_v18_before_rename RENAME TO serial_v18_renamed;
ALTER SEQUENCE serial_v18_before_rename_id_seq RENAME TO serial_v18_renamed_id_seq;
CREATE TABLE serial_v18_no_inherit (id bigint NOT NULL NO INHERIT);
CREATE SEQUENCE serial_v18_no_inherit_id_seq OWNED BY serial_v18_no_inherit.id;
ALTER TABLE serial_v18_no_inherit ALTER id SET DEFAULT nextval('serial_v18_no_inherit_id_seq');
CREATE TABLE serial_v18_not_valid (id bigserial);
ALTER TABLE serial_v18_not_valid ALTER id DROP NOT NULL;
ALTER TABLE serial_v18_not_valid ADD CONSTRAINT serial_v18_pending NOT NULL id NOT VALID;
