-- Tables of MySQL and MariaDB: every clause both servers know

CREATE TABLE mytables_types (
  id int unsigned NOT NULL AUTO_INCREMENT,
  zero_filled int(5) ZEROFILL,
  price decimal(10,2) UNSIGNED ZEROFILL DEFAULT 1.50,
  ratio double DEFAULT 1e10,
  negative int DEFAULT -1,
  born year DEFAULT 2020,
  flag tinyint(1) DEFAULT 1,
  bits bit(3) DEFAULT b'101',
  padded binary(4) DEFAULT 'ab',
  bytes varbinary(10) DEFAULT 0x00FF10,
  status enum('a,b', '(c)', 'it''s') DEFAULT 'it''s',
  tags set('x', 'back\\slash') DEFAULT 'x',
  blank varchar(10) NOT NULL DEFAULT '',
  null_text varchar(10) DEFAULT 'NULL',
  quoted varchar(60) DEFAULT 'it''s a \\ back\nslash\t"q" `b`; -- /* x */',
  long_text text,
  place point,
  created_at datetime(3) DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),
  nullable_at timestamp NULL,
  seen_at timestamp NULL DEFAULT CURRENT_TIMESTAMP,
  fixed_at timestamp NOT NULL DEFAULT '2020-01-01 12:00:00',
  computed int DEFAULT (1 + 2),
  random_id char(36) DEFAULT (uuid()),
  PRIMARY KEY (id)
);

CREATE TABLE mytables_generated (
  id int NOT NULL PRIMARY KEY,
  name varchar(20) NOT NULL,
  doubled int GENERATED ALWAYS AS (id * 2) STORED,
  label varchar(60) GENERATED ALWAYS AS (concat('a''b, (', name, '\\', 'new
  line')) VIRTUAL COMMENT 'computed, (x)'
);

-- Characters of four bytes, which the servers print in some of their character sets only
CREATE TABLE mytables_four_bytes (
  id int NOT NULL PRIMARY KEY COMMENT 'é ж 漢',
  mood varchar(20) DEFAULT (concat('😀', 'é')),
  label varchar(60) GENERATED ALWAYS AS (concat('é 😀 ', id)) STORED,
  CONSTRAINT mytables_four_bytes_mood CHECK (mood <> '😀 漢')
) DEFAULT CHARSET=utf8mb4 COMMENT 'é ж 漢';
CREATE TABLE mytables_four_bytes_list (id int, mood varchar(20)) DEFAULT CHARSET=utf8mb4
  PARTITION BY LIST COLUMNS (mood) (PARTITION p0 VALUES IN ('😀', 'é') COMMENT 'é ж 漢');

-- Accepted by a session that is not strict only, also for the index and the foreign key
SET @saved_sql_mode = @@sql_mode, sql_mode = '';
CREATE TABLE mytables_repeated_parent (id int PRIMARY KEY);
CREATE TABLE mytables_repeated_values (
  id int PRIMARY KEY, answer enum('y', 'n', 'Y') DEFAULT 'n', tags set('a', 'a'), parent_id int,
  KEY mytables_repeated_answer (answer),
  CONSTRAINT mytables_repeated_fk FOREIGN KEY (parent_id) REFERENCES mytables_repeated_parent (id)
);
CREATE TABLE mytables_equal_by_accent (a enum('resume', 'résumé') COLLATE utf8mb4_unicode_ci);
CREATE TABLE mytables_equal_by_letters (a set('ss', 'ß') CHARACTER SET latin1 COLLATE latin1_german2_ci);
CREATE TABLE mytables_equal_by_language (a enum('c', 'ch') CHARACTER SET utf8mb4 COLLATE utf8mb4_lithuanian_ci);
CREATE TABLE mytables_equal_by_character_set (a enum('m', 'n') CHARACTER SET macce COLLATE macce_general_ci);
SET sql_mode = @saved_sql_mode;

CREATE TABLE mytables_comments (
  id int NOT NULL PRIMARY KEY COMMENT 'plain',
  tricky varchar(20) DEFAULT 'x' COMMENT 'it''s a \\ back\nslash\t"q" `b`; COMMENT ''x'' -- /* x */',
  KEY mytables_comments_idx (tricky) COMMENT 'index''s \\ comment'
) COMMENT 'table''s \\ comment
second line
PARTITION BY nothing';

CREATE TABLE `mytables_odd ``name` (
  `a,b` int NOT NULL,
  `c(d` int,
  `e'f` int,
  `back``tick` int CHECK (`back``tick` > 0),
  PRIMARY KEY (`a,b`),
  KEY `odd,(idx` (`c(d`, `e'f`),
  KEY `odd``idx` (`e'f`)
);

-- Character sets
CREATE TABLE mytables_latin1 (
  inherited varchar(5),
  other varchar(5) COLLATE latin1_bin,
  wide varchar(5) CHARACTER SET utf8mb4
) DEFAULT CHARSET=latin1;
CREATE TABLE mytables_collated (
  inherited varchar(5),
  charset_default varchar(5) COLLATE latin1_swedish_ci
) DEFAULT CHARSET=latin1 COLLATE=latin1_bin;

-- Table options
CREATE TABLE mytables_options (id int PRIMARY KEY, a varchar(20))
  ROW_FORMAT=COMPRESSED KEY_BLOCK_SIZE=8 STATS_PERSISTENT=1 STATS_AUTO_RECALC=0 STATS_SAMPLE_PAGES=20
  MIN_ROWS=10 MAX_ROWS=1000 AVG_ROW_LENGTH=100 AUTO_INCREMENT=500;
CREATE TABLE mytables_dynamic (id int PRIMARY KEY) ROW_FORMAT=DYNAMIC COMMENT 'options and a comment';
CREATE TABLE mytables_myisam (
  grp int NOT NULL,
  id int NOT NULL AUTO_INCREMENT,
  body varchar(20),
  PRIMARY KEY (grp, id),
  KEY mytables_myisam_body (body) KEY_BLOCK_SIZE=1024
) ENGINE=MyISAM PACK_KEYS=1 CHECKSUM=1 DELAY_KEY_WRITE=1;
CREATE TABLE mytables_part_a (a int) ENGINE=MyISAM;
CREATE TABLE mytables_part_b (a int) ENGINE=MyISAM;
CREATE TABLE mytables_z_merge (a int) ENGINE=MERGE UNION=(mytables_part_a, mytables_part_b) INSERT_METHOD=LAST;
CREATE TABLE mytables_memory (
  id int PRIMARY KEY,
  a varchar(20),
  KEY mytables_memory_btree (a) USING BTREE,
  KEY mytables_memory_hash (a) USING HASH
) ENGINE=MEMORY;

-- Keys
CREATE TABLE mytables_keys (
  long_name varchar(300) NOT NULL,
  rank_no int NOT NULL,
  body text,
  area geometry NOT NULL,
  PRIMARY KEY (long_name(10), rank_no DESC) COMMENT 'primary key comment',
  UNIQUE KEY mytables_keys_prefix (body(5), rank_no DESC),
  KEY mytables_keys_using (rank_no) USING BTREE,
  KEY mytables_keys_a_b (rank_no, long_name(3)),
  KEY mytables_keysa (rank_no),
  FULLTEXT KEY mytables_keys_ft (body),
  SPATIAL KEY mytables_keys_sp (area)
);
-- An AUTO_INCREMENT column that is not the primary key
CREATE TABLE mytables_counter (
  code varchar(10) PRIMARY KEY,
  a int,
  id int NOT NULL AUTO_INCREMENT,
  UNIQUE KEY mytables_counter_z (id),
  KEY mytables_counter_b (a, id),
  KEY mytables_counter_a (a)
);
CREATE TABLE mytables_counter_no_pk (id int NOT NULL AUTO_INCREMENT, a int, KEY k (id, a)) AUTO_INCREMENT=100;
-- One that allows NULL: a row without a value gets NULL and no number. "NULL AUTO_INCREMENT" would be NOT NULL
CREATE TABLE mytables_counter_null (id int AUTO_INCREMENT NULL COMMENT 'optional', a int, UNIQUE KEY mytables_counter_null_id (id));

-- CHECK constraints
CREATE TABLE mytables_checks (
  id int PRIMARY KEY,
  a varchar(20),
  b int CHECK (b > 1),
  CONSTRAINT mytables_checks_z CHECK (a <> 'x\'y, ('),
  CONSTRAINT mytables_checks_a CHECK (a <> 'p
   q\\n' AND b IN (2, 3))
);

-- Partitions
CREATE TABLE mytables_range (id int NOT NULL, d date NOT NULL, y int, KEY mytables_range_y (y))
  COMMENT 'partitioned'
  PARTITION BY RANGE (YEAR(d)) SUBPARTITION BY HASH (TO_DAYS(d)) SUBPARTITIONS 2 (
    PARTITION p0 VALUES LESS THAN (1990) COMMENT 'it''s',
    PARTITION `p 1` VALUES LESS THAN MAXVALUE
  );
CREATE TABLE mytables_range_columns (id int NOT NULL, y int, d date NOT NULL)
  PARTITION BY RANGE COLUMNS (y, d) (
    PARTITION p0 VALUES LESS THAN (1990, '2020-01-01') MAX_ROWS=10,
    PARTITION p1 VALUES LESS THAN (MAXVALUE, MAXVALUE)
  );
CREATE TABLE mytables_range_named (id int, d date)
  PARTITION BY RANGE (YEAR(d)) SUBPARTITION BY KEY (id) (
    PARTITION p0 VALUES LESS THAN (1990) (SUBPARTITION s0, SUBPARTITION s1),
    PARTITION p1 VALUES LESS THAN (2000) (SUBPARTITION s2, SUBPARTITION s3)
  );
CREATE TABLE mytables_list (id int NOT NULL, y int)
  PARTITION BY LIST (y) (PARTITION p0 VALUES IN (1, 2, NULL), PARTITION p1 VALUES IN (3, 4));
CREATE TABLE mytables_list_columns (id int NOT NULL, y varchar(10))
  PARTITION BY LIST COLUMNS (y) (PARTITION p0 VALUES IN ('a', 'it''s \\, ('), PARTITION p1 VALUES IN ('c'));
CREATE TABLE mytables_hash (id int NOT NULL, y int) PARTITION BY LINEAR HASH (id) PARTITIONS 4;
CREATE TABLE mytables_key (id int NOT NULL PRIMARY KEY, y int) PARTITION BY KEY () PARTITIONS 3;
CREATE TABLE mytables_key_algorithm (id int NOT NULL PRIMARY KEY)
  PARTITION BY KEY ALGORITHM=1 (id) (PARTITION a, PARTITION b);

-- Foreign keys: composite, self-referencing, and each action
CREATE TABLE mytables_target (id int PRIMARY KEY);
CREATE TABLE mytables_parent (region int, code int, up_region int, up_code int, PRIMARY KEY (region, code),
  CONSTRAINT mytables_fk_self FOREIGN KEY (up_region, up_code) REFERENCES mytables_parent (region, code));
CREATE TABLE mytables_child (
  id int PRIMARY KEY, a int, b int, c int, d int,
  CONSTRAINT mytables_fk_cascade FOREIGN KEY (a, b) REFERENCES mytables_parent (region, code) ON DELETE SET NULL ON UPDATE CASCADE,
  CONSTRAINT mytables_fk_restrict FOREIGN KEY (c) REFERENCES mytables_target (id) ON DELETE RESTRICT,
  CONSTRAINT mytables_fk_none FOREIGN KEY (d) REFERENCES mytables_target (id) ON DELETE NO ACTION
);

-- Foreign keys that only a session without checks creates: the table is gone, or came later with its column in another case
CREATE TABLE mytables_dropped (id int PRIMARY KEY);
CREATE TABLE mytables_orphan (id int PRIMARY KEY, dropped_id int, later_id int,
  CONSTRAINT mytables_fk_orphan FOREIGN KEY (dropped_id) REFERENCES mytables_dropped (id) ON DELETE CASCADE);
SET @saved_checks = @@foreign_key_checks, foreign_key_checks = OFF;
DROP TABLE mytables_dropped;
ALTER TABLE mytables_orphan ADD CONSTRAINT mytables_fk_later FOREIGN KEY (later_id) REFERENCES mytables_created_later (ID);
CREATE TABLE mytables_created_later (id int PRIMARY KEY);
SET foreign_key_checks = @saved_checks;

-- Every pair of actions, to a table that comes later by name, and tables that refer to each other
CREATE TABLE mytables_z_later (id int PRIMARY KEY, actions_id int);
CREATE TABLE mytables_actions (id int PRIMARY KEY, z_id int,
  CONSTRAINT mytables_action_00 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id),
  CONSTRAINT mytables_action_01 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON UPDATE RESTRICT,
  CONSTRAINT mytables_action_02 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON UPDATE CASCADE,
  CONSTRAINT mytables_action_03 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON UPDATE SET NULL,
  CONSTRAINT mytables_action_04 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON UPDATE NO ACTION,
  CONSTRAINT mytables_action_05 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE RESTRICT,
  CONSTRAINT mytables_action_06 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE RESTRICT ON UPDATE RESTRICT,
  CONSTRAINT mytables_action_07 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT mytables_action_08 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE RESTRICT ON UPDATE SET NULL,
  CONSTRAINT mytables_action_09 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE RESTRICT ON UPDATE NO ACTION,
  CONSTRAINT mytables_action_10 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE CASCADE,
  CONSTRAINT mytables_action_11 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE CASCADE ON UPDATE RESTRICT,
  CONSTRAINT mytables_action_12 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT mytables_action_13 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE CASCADE ON UPDATE SET NULL,
  CONSTRAINT mytables_action_14 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE CASCADE ON UPDATE NO ACTION,
  CONSTRAINT mytables_action_15 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE SET NULL,
  CONSTRAINT mytables_action_16 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE SET NULL ON UPDATE RESTRICT,
  CONSTRAINT mytables_action_17 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE SET NULL ON UPDATE CASCADE,
  CONSTRAINT mytables_action_18 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE SET NULL ON UPDATE SET NULL,
  CONSTRAINT mytables_action_19 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE SET NULL ON UPDATE NO ACTION,
  CONSTRAINT mytables_action_20 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE NO ACTION,
  CONSTRAINT mytables_action_21 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE NO ACTION ON UPDATE RESTRICT,
  CONSTRAINT mytables_action_22 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE NO ACTION ON UPDATE CASCADE,
  CONSTRAINT mytables_action_23 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE NO ACTION ON UPDATE SET NULL,
  CONSTRAINT mytables_action_24 FOREIGN KEY (z_id) REFERENCES mytables_z_later (id) ON DELETE NO ACTION ON UPDATE NO ACTION);
ALTER TABLE mytables_z_later ADD CONSTRAINT mytables_fk_cycle FOREIGN KEY (actions_id) REFERENCES mytables_actions (id) ON DELETE SET NULL;

-- Without a primary key, the first unique key that allows no NULL takes its place
CREATE TABLE mytables_no_primary_key (a int NOT NULL, b int NOT NULL, c int, UNIQUE KEY mytables_z (a), UNIQUE KEY mytables_y (b), UNIQUE KEY mytables_x (c), KEY mytables_w (b));
