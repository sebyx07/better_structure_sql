-- requires server_version_num >= 170000
-- Statistics targets of an EXCLUDE constraint: the partitions get the one of the parent when it is set. These have it, or another one,
-- or none because they came later. Their names sort before the one of the parent
CREATE TABLE idx_z_slots (kind text, slot integer, CONSTRAINT idx_z_slots_excl EXCLUDE USING btree (kind WITH =, (slot / 10) WITH =)) PARTITION BY LIST (kind);
CREATE TABLE idx_a_slots PARTITION OF idx_z_slots FOR VALUES IN ('a');
CREATE TABLE idx_b_slots PARTITION OF idx_z_slots FOR VALUES IN ('b') PARTITION BY LIST (kind);
CREATE TABLE idx_a_slots_nested PARTITION OF idx_b_slots FOR VALUES IN ('b');
ALTER INDEX idx_z_slots_excl ALTER COLUMN 2 SET STATISTICS 60;
ALTER INDEX idx_b_slots_kind_expr_excl ALTER COLUMN 2 SET STATISTICS 70;
ALTER INDEX idx_a_slots_nested_kind_expr_excl ALTER COLUMN 2 SET STATISTICS 80;
CREATE TABLE idx_c_slots PARTITION OF idx_z_slots FOR VALUES IN ('c');
