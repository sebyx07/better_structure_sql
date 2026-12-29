-- requires mariadb
-- Tables of MariaDB

CREATE TABLE mytables_ma_types (
  id int PRIMARY KEY,
  address4 varchar(20),
  address6 inet6 DEFAULT '::1',
  packed varchar(100) COMPRESSED,
  packed_text text COMPRESSED,
  hidden int INVISIBLE DEFAULT 3 COMMENT 'hidden',
  payload json,
  payload_default json DEFAULT '{}' COMMENT 'json',
  payload_required json NOT NULL,
  not_json longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin CHECK (json_valid(not_json) AND id > 1),
  loose_json longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci CHECK (json_valid(loose_json)),
  checked int CHECK (checked > 1),
  checked_default varchar(10) DEFAULT 'x' COMMENT 'comment, then CHECK' CHECK (checked_default <> 'a,b'),
  called varchar(20) DEFAULT concat('a', 'b'),
  branch varchar(20) DEFAULT (CASE WHEN 1 THEN 'a' ELSE 'b' END),
  collated varchar(20) DEFAULT ('a' COLLATE utf8mb4_bin),
  later datetime DEFAULT (current_timestamp() + INTERVAL 1 DAY),
  place point REF_SYSTEM_ID=4326,
  seen_at timestamp NULL CHECK (seen_at > '2019-01-01 00:00:00'),
  seen_late int AS (seen_at > '2020-01-01 00:00:00') VIRTUAL,
  seen_since timestamp NOT NULL DEFAULT '2020-01-01 00:00:00',
  CONSTRAINT mytables_ma_types_check CHECK (id > 0)
);
CREATE TABLE mytables_ma_binary (a varchar(5), j json, UNIQUE KEY u (a)) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_bin;

-- System versioning and periods
CREATE TABLE mytables_ma_versioned (
  id int PRIMARY KEY, a int, b int WITHOUT SYSTEM VERSIONING,
  UNIQUE KEY mytables_ma_versioned_a (a), KEY mytables_ma_versioned_b (b)
) COMMENT 'versioned' WITH SYSTEM VERSIONING;
CREATE TABLE mytables_ma_versioned_columns (
  id int PRIMARY KEY,
  valid_from timestamp(6) GENERATED ALWAYS AS ROW START,
  valid_to timestamp(6) GENERATED ALWAYS AS ROW END INVISIBLE,
  PERIOD FOR SYSTEM_TIME (valid_from, valid_to)
) WITH SYSTEM VERSIONING;
CREATE TABLE mytables_ma_versioned_limit (id int, a int) WITH SYSTEM VERSIONING
  PARTITION BY SYSTEM_TIME LIMIT 1000 (PARTITION p0 HISTORY, PARTITION pn CURRENT);
CREATE TABLE mytables_ma_versioned_interval (id int, a int) WITH SYSTEM VERSIONING
  PARTITION BY SYSTEM_TIME INTERVAL 1 MONTH STARTS '2024-01-01 00:00:00' (PARTITION p0 HISTORY, PARTITION pn CURRENT);
CREATE TABLE mytables_ma_period (
  room int, starts_on date, ends_on date,
  PERIOD FOR stay (starts_on, ends_on),
  UNIQUE KEY mytables_ma_overlaps (room, stay WITHOUT OVERLAPS)
);
-- The first of these keys stands in for the primary key, and orders the rows
CREATE TABLE mytables_ma_period_first (
  room int NOT NULL, starts_on date NOT NULL, ends_on date NOT NULL, other int NOT NULL, PERIOD FOR stay (starts_on, ends_on),
  UNIQUE KEY mytables_ma_z (room, stay WITHOUT OVERLAPS), UNIQUE KEY mytables_ma_a (other)
);
CREATE TABLE mytables_ma_period_key (
  room int, starts_on date, ends_on date,
  PERIOD FOR stay (starts_on, ends_on),
  PRIMARY KEY (room, stay WITHOUT OVERLAPS)
);

-- Options and keys
CREATE TABLE mytables_ma_options (id int PRIMARY KEY) PAGE_COMPRESSED=1 PAGE_COMPRESSION_LEVEL=3 ENCRYPTED=NO;
CREATE TABLE mytables_ma_aria (id int PRIMARY KEY) ENGINE=Aria TRANSACTIONAL=0 PAGE_CHECKSUM=1;
CREATE TABLE mytables_ma_ignored (
  id int PRIMARY KEY, a int, body text,
  KEY mytables_ma_ignored_idx (a) IGNORED,
  KEY mytables_ma_ignored_hash (a) USING HASH,
  UNIQUE KEY mytables_ma_unique_text (body)
);

-- A foreign key that cascades from a column that allows NULL to one that does not: only a session that is not strict creates it
SET @saved_mode = @@sql_mode, sql_mode = '';
CREATE TABLE mytables_ma_nullable (id int PRIMARY KEY, code int, KEY (code));
CREATE TABLE mytables_ma_nullable_child (
  id int PRIMARY KEY, code int NOT NULL, CONSTRAINT mytables_ma_cascade FOREIGN KEY (code) REFERENCES mytables_ma_nullable (code) ON UPDATE CASCADE
);
SET sql_mode = @saved_mode;
