-- requires mysql >= 8.0.30
-- Tables of MySQL

CREATE TABLE mytables_my_columns (
  id int PRIMARY KEY,
  hidden int DEFAULT 3 INVISIBLE COMMENT 'hidden',
  place point NOT NULL SRID 4326 COMMENT 'WGS 84',
  loose_place point SRID 4326,
  payload json DEFAULT (json_array('a', 'b\'c, (')),
  body text DEFAULT ('abc'),
  origin point DEFAULT (point(1, 2)),
  raw_bytes blob DEFAULT (0x0102),
  unset int DEFAULT (NULL),
  tags json,
  KEY mytables_my_hidden (hidden) INVISIBLE,
  KEY mytables_my_lower ((lower(cast(hidden AS char))), id DESC),
  KEY mytables_my_multi ((cast(tags -> '$[*]' AS unsigned ARRAY))),
  SPATIAL KEY mytables_my_place (place)
);
-- Only the second key can stand for the AUTO_INCREMENT column
CREATE TABLE mytables_my_counter (a int, id int NOT NULL AUTO_INCREMENT, KEY mytables_my_a ((abs(a)), id), KEY mytables_my_b (id));
CREATE TABLE mytables_my_fulltext (id int PRIMARY KEY, a text, FULLTEXT KEY mytables_my_ngram (a) WITH PARSER ngram COMMENT 'n');
CREATE TABLE mytables_my_checks (
  id int PRIMARY KEY,
  a int,
  CONSTRAINT mytables_my_off CHECK (a > 1) NOT ENFORCED,
  CONSTRAINT mytables_my_on CHECK (a <> 3)
);
CREATE TABLE mytables_my_options (id int PRIMARY KEY, a text) COMPRESSION='zlib' AUTOEXTEND_SIZE=4M;
CREATE TABLE mytables_my_tablespace (id int PRIMARY KEY) TABLESPACE=innodb_file_per_table;
CREATE TABLE mytables_my_secondary (id int PRIMARY KEY, a int NOT SECONDARY) SECONDARY_ENGINE=rapid;

-- A generated invisible primary key (8.0.30)
SET sql_generate_invisible_primary_key = ON;
CREATE TABLE mytables_my_no_key (a int);
SET sql_generate_invisible_primary_key = OFF;

-- None of these keys can stand in for the missing primary key: an expression, a virtual column, a column that allows NULL
CREATE TABLE mytables_my_no_stand_in (
  a int NOT NULL, b int, v int AS (a + 1) VIRTUAL NOT NULL,
  UNIQUE KEY mytables_my_z (a, (a + 1)), UNIQUE KEY mytables_my_m (v), UNIQUE KEY mytables_my_a (b)
);

-- Zero dates: the server refuses them unless told otherwise
CREATE TABLE mytables_my_zero_ref (id int PRIMARY KEY);
SET @saved_sql_mode = @@sql_mode, sql_mode = '';
CREATE TABLE mytables_my_zero_dates (
  id int PRIMARY KEY,
  ref_id int,
  created_at datetime NOT NULL DEFAULT '0000-00-00 00:00:00',
  month_of date DEFAULT '2020-01-00',
  updated_at timestamp NOT NULL DEFAULT '0000-00-00 00:00:00',
  fixed_at timestamp NOT NULL DEFAULT '2020-01-01 12:00:00',
  KEY mytables_my_zero_idx (created_at),
  CONSTRAINT mytables_my_zero_fk FOREIGN KEY (ref_id) REFERENCES mytables_my_zero_ref (id)
);
SET sql_mode = @saved_sql_mode;
