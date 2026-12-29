-- requires server_version_num >= 170000
-- An EXCLUDE constraint of a partitioned table, which its partitions get as well: one under the name PostgreSQL gives it, one under another
CREATE TABLE late_b_parts (id integer, value integer) PARTITION BY RANGE (id);
CREATE TABLE late_b_parts_1 PARTITION OF late_b_parts FOR VALUES FROM (0) TO (10);
CREATE TABLE late_b_parts_2 PARTITION OF late_b_parts FOR VALUES FROM (10) TO (20) PARTITION BY RANGE (id);
CREATE TABLE late_b_parts_2_1 PARTITION OF late_b_parts_2 FOR VALUES FROM (10) TO (15);
CREATE FUNCTION late_b_part_value(late_b_parts) RETURNS integer LANGUAGE sql IMMUTABLE AS 'SELECT $1.value';
ALTER TABLE late_b_parts ADD CONSTRAINT late_b_parts_excl EXCLUDE USING btree (id WITH =, late_b_part_value(ROW(id, value)::late_b_parts) WITH =);
ALTER TABLE late_b_parts_2_1 RENAME CONSTRAINT late_b_parts_2_1_id_late_b_part_value_excl TO late_b_renamed;
