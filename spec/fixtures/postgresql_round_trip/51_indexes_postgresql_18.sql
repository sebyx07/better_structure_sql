-- requires server_version_num >= 180000
CREATE TABLE idx_periods (id int4range, valid daterange, CONSTRAINT idx_periods_uniq UNIQUE (id, valid WITHOUT OVERLAPS));
CREATE TABLE idx_v18 (id int4range, valid daterange, user_id int, org int,
  CONSTRAINT idx_v18_period_fk FOREIGN KEY (id, PERIOD valid) REFERENCES idx_periods (id, PERIOD valid),
  CONSTRAINT idx_v18_unenforced_fk FOREIGN KEY (org, user_id) REFERENCES idx_users (org, id) NOT ENFORCED);
-- A partition may have validated a key that is still NOT VALID on the partitioned table
CREATE TABLE idx_v18_parts (id int, user_id int) PARTITION BY RANGE (id);
CREATE TABLE idx_v18_parts_low PARTITION OF idx_v18_parts FOR VALUES FROM (0) TO (1000);
CREATE TABLE idx_v18_parts_high PARTITION OF idx_v18_parts FOR VALUES FROM (1000) TO (MAXVALUE);
ALTER TABLE idx_v18_parts ADD CONSTRAINT idx_v18_parts_fk FOREIGN KEY (user_id) REFERENCES idx_users (id) NOT VALID;
ALTER TABLE idx_v18_parts_low VALIDATE CONSTRAINT idx_v18_parts_fk;
