-- Indexes, extended statistics and foreign keys on partitions.

CREATE TABLE idx_docs (
  id bigint PRIMARY KEY,
  kind text NOT NULL,
  title varchar(200),
  "we;ird" text,
  tags text[],
  active boolean,
  created_at timestamptz
);
CREATE INDEX "idx ON ONLY docs;" ON idx_docs (kind);
CREATE INDEX "idx ""quoted"" ON ONLY docs" ON idx_docs (title);
CREATE INDEX idx_docs_literal ON idx_docs (lower(title), (kind || ' ON ONLY ;')) WHERE kind <> 'a;' AND "we;ird" <> ' ON ONLY ';
CREATE INDEX idx_docs_respelled ON idx_docs (id) WHERE title IN ('a', 'it''s ON ONLY') AND id BETWEEN 1 AND 9 AND active;
CREATE INDEX idx_docs_active ON idx_docs (id) WHERE active;
CREATE INDEX idx_docs_options ON idx_docs USING gin (tags) WITH (fastupdate = off, gin_pending_list_limit = 128);
CREATE INDEX idx_docs_fill ON idx_docs (created_at DESC) INCLUDE (kind) WITH (fillfactor = 70);
CREATE INDEX idx_docs_collation ON idx_docs (title COLLATE "C" varchar_pattern_ops, kind COLLATE "POSIX" NULLS FIRST);
CREATE INDEX idx_docs_opclass ON idx_docs USING brin (id int8_minmax_multi_ops (values_per_range = 16)) WITH (pages_per_range = 32);
CREATE INDEX idx_docs_targets ON idx_docs (id, lower(title), upper(kind));
ALTER INDEX idx_docs_targets ALTER COLUMN 2 SET STATISTICS 500;
ALTER INDEX idx_docs_targets ALTER COLUMN 3 SET STATISTICS 0;

-- Partitions of two levels; idx_a_logs_2023 sorts before its parent
CREATE TABLE idx_logs (id bigint NOT NULL, logged_on date NOT NULL, level text, body text) PARTITION BY RANGE (logged_on);
CREATE TABLE idx_a_logs_2023 PARTITION OF idx_logs FOR VALUES FROM ('2023-01-01') TO ('2024-01-01');
CREATE TABLE idx_logs_2024 PARTITION OF idx_logs FOR VALUES FROM ('2024-01-01') TO ('2025-01-01') PARTITION BY RANGE (id);
CREATE TABLE idx_logs_2024_low PARTITION OF idx_logs_2024 FOR VALUES FROM (0) TO (1000);
CREATE TABLE idx_logs_2024_high PARTITION OF idx_logs_2024 FOR VALUES FROM (1000) TO (MAXVALUE);

-- One CREATE INDEX restores these
CREATE INDEX "idx_logs ON ONLY level" ON idx_logs (level, lower(body)) INCLUDE (id) WITH (fillfactor = 80);
CREATE INDEX idx_logs_target ON idx_logs (upper(body));
ALTER INDEX idx_logs_target ALTER COLUMN 1 SET STATISTICS 300;
-- An index of one partition, and of one level
CREATE INDEX idx_logs_one_partition ON idx_logs_2024_low (body) WHERE level = 'error';
CREATE INDEX idx_logs_one_level ON idx_logs_2024 (body);

-- These differ between partitions: numbered name, custom name, own settings, own target, missing index
CREATE INDEX idx_logs_level_numbered ON idx_logs (level, lower(body)) INCLUDE (id) WHERE id > 5;
CREATE INDEX idx_logs_custom ON ONLY idx_logs (id, level);
CREATE INDEX idx_custom_2023 ON idx_a_logs_2023 (id, level);
CREATE INDEX idx_custom_2024 ON idx_logs_2024 (id, level);
ALTER INDEX idx_logs_custom ATTACH PARTITION idx_custom_2023;
ALTER INDEX idx_logs_custom ATTACH PARTITION idx_custom_2024;
CREATE INDEX idx_logs_settings ON idx_logs (level);
ALTER INDEX idx_a_logs_2023_level_idx SET (fillfactor = 50);
CREATE INDEX idx_logs_own_target ON idx_logs (md5(body));
ALTER INDEX idx_logs_2024_low_md5_idx ALTER COLUMN 1 SET STATISTICS 200;
CREATE INDEX idx_logs_partial ON ONLY idx_logs (body, id);
CREATE INDEX idx_partial_2023 ON idx_a_logs_2023 (body, id);
ALTER INDEX idx_logs_partial ATTACH PARTITION idx_partial_2023;
CREATE INDEX idx_logs_nowhere ON ONLY idx_logs (logged_on, id);
COMMENT ON INDEX idx_custom_2023 IS 'Attached under its own name';

-- The partitioned index must not adopt the partition's own one, whichever table name sorts first
CREATE INDEX idx_logs_same ON idx_logs (id);
CREATE INDEX idx_a_same ON idx_a_logs_2023 (id DESC);
CREATE TABLE "Idx_Trips" (id int, user_id int) PARTITION BY RANGE (id);
CREATE TABLE idx_a_trips PARTITION OF "Idx_Trips" FOR VALUES FROM (0) TO (10);
CREATE INDEX idx_trips_user ON "Idx_Trips" (user_id);
CREATE INDEX idx_trips_own ON idx_a_trips (user_id);

-- A partition index on a cast keeps the name of a column that was renamed since. Under its new name it would take
-- idx_renames_1_path_idx, which the partition's index on the plain column has
CREATE TABLE idx_renames (id int, page text) PARTITION BY LIST (id);
CREATE TABLE idx_renames_1 PARTITION OF idx_renames FOR VALUES IN (1);
CREATE TABLE idx_renames_2 PARTITION OF idx_renames FOR VALUES IN (2);
CREATE INDEX idx_renames_cast ON idx_renames ((page::varchar));
ALTER TABLE idx_renames RENAME COLUMN page TO path;
CREATE INDEX idx_renames_plain ON idx_renames (path);
ALTER INDEX idx_renames_2_path_idx RENAME TO idx_renames_2_custom;
-- The old name can be the start of the new one
CREATE TABLE idx_grown (id int, page text) PARTITION BY LIST (id);
CREATE TABLE idx_grown_1 PARTITION OF idx_grown FOR VALUES IN (1);
CREATE INDEX idx_grown_cast ON idx_grown ((page::varchar));
ALTER TABLE idx_grown RENAME COLUMN page TO page2;

-- A constraint of a partition can back the partition's index
CREATE TABLE idx_parts (id int NOT NULL, region text NOT NULL) PARTITION BY LIST (region);
CREATE TABLE idx_parts_eu PARTITION OF idx_parts (CONSTRAINT idx_parts_eu_own UNIQUE (id, region)) FOR VALUES IN ('eu');
CREATE TABLE idx_parts_us PARTITION OF idx_parts FOR VALUES IN ('us');
CREATE UNIQUE INDEX idx_parts_unique ON idx_parts (id, region);
CREATE TABLE idx_shops (id int NOT NULL, region text NOT NULL) PARTITION BY LIST (region);
CREATE TABLE idx_shops_eu PARTITION OF idx_shops (CONSTRAINT idx_shops_eu_own UNIQUE (id, region)) FOR VALUES IN ('eu');
CREATE TABLE idx_shops_us PARTITION OF idx_shops FOR VALUES IN ('us');
CREATE UNIQUE INDEX idx_shops_us_own ON idx_shops_us (id, region);
CREATE UNIQUE INDEX idx_shops_unique ON idx_shops (id, region);

-- Extended statistics
CREATE STATISTICS idx_stat_all ON kind, title FROM idx_docs;
CREATE STATISTICS "idx Stat;" (ndistinct) ON id, kind, "we;ird" FROM idx_docs;
CREATE STATISTICS idx_stat_expressions (dependencies, mcv) ON kind, lower(title), (id % 10) FROM idx_docs;
CREATE STATISTICS idx_stat_expression ON (id % 7) FROM idx_docs;
CREATE STATISTICS idx_stat_respelled ON kind, (title IN ('a', 'it''s b')), (id * (- '5'::integer)), (- '1'::integer) FROM idx_docs;
ALTER STATISTICS idx_stat_expressions SET STATISTICS 400;
ALTER STATISTICS idx_stat_expression SET STATISTICS 0;
COMMENT ON STATISTICS idx_stat_all IS 'It''s; correlated';
CREATE STATISTICS idx_stat_partitioned ON id, level FROM idx_logs;
CREATE STATISTICS idx_stat_partition ON id, level FROM idx_logs_2024_low;

-- Foreign keys: of one partition, and with an own name under the key of the partitioned table
CREATE TABLE idx_users (id int PRIMARY KEY, org int, UNIQUE (org, id));
CREATE TABLE idx_visits (id int NOT NULL, day date NOT NULL, user_id int, org int) PARTITION BY RANGE (day);
CREATE TABLE idx_visits_2023 PARTITION OF idx_visits FOR VALUES FROM ('2023-01-01') TO ('2024-01-01');
CREATE TABLE idx_visits_2024 PARTITION OF idx_visits FOR VALUES FROM ('2024-01-01') TO ('2025-01-01') PARTITION BY RANGE (id);
CREATE TABLE idx_visits_2024_low PARTITION OF idx_visits_2024 FOR VALUES FROM (0) TO (1000);
CREATE TABLE idx_visits_2024_high PARTITION OF idx_visits_2024 FOR VALUES FROM (1000) TO (MAXVALUE);
ALTER TABLE idx_visits_2023 ADD CONSTRAINT idx_visits_only_here_fk FOREIGN KEY (org, user_id) REFERENCES idx_users (org, id);
ALTER TABLE idx_visits_2023 ADD CONSTRAINT idx_visits_own_fk FOREIGN KEY (user_id) REFERENCES idx_users (id) ON DELETE CASCADE;
ALTER TABLE idx_visits_2024_low ADD CONSTRAINT idx_visits_leaf_fk FOREIGN KEY (user_id) REFERENCES idx_users (id) ON DELETE CASCADE;
ALTER TABLE idx_visits_2024 ADD CONSTRAINT idx_visits_middle_fk FOREIGN KEY (user_id) REFERENCES idx_users (id) ON DELETE CASCADE;
ALTER TABLE idx_visits ADD CONSTRAINT idx_visits_user_fk FOREIGN KEY (user_id) REFERENCES idx_users (id) ON DELETE CASCADE;
ALTER TABLE idx_visits_2024_high RENAME CONSTRAINT idx_visits_middle_fk TO idx_visits_renamed_fk;
-- A key that references a partitioned table
CREATE TABLE idx_regions (id int, region text, PRIMARY KEY (id, region)) PARTITION BY LIST (region);
CREATE TABLE idx_regions_eu PARTITION OF idx_regions FOR VALUES IN ('eu');
ALTER TABLE idx_parts ADD CONSTRAINT idx_parts_region_fk FOREIGN KEY (id, region) REFERENCES idx_regions MATCH FULL;

-- The index of a constraint can have statistics targets too
CREATE TABLE idx_bookings (room integer, during tstzrange,
  CONSTRAINT "idx_Bookings overlap" EXCLUDE USING gist (int4range(room, room, '[]') WITH &&, during WITH &&, tstzrange(lower(during), NULL) WITH &&));
ALTER INDEX "idx_Bookings overlap" ALTER COLUMN 1 SET STATISTICS 50;
ALTER INDEX "idx_Bookings overlap" ALTER COLUMN 3 SET STATISTICS 0;
