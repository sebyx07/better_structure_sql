-- Views, routines, triggers and events that MySQL and MariaDB both accept, for the mysql client
-- (keep comments: "mysql --comments"). Everything here is prefixed mycode_.

CREATE TABLE mycode_items (
  id INT PRIMARY KEY,
  name VARCHAR(100),
  qty INT,
  begin INT,
  end INT
);

-- Views: attributes, explicit column lists, names and texts that look like syntax

CREATE VIEW mycode_v_plain AS SELECT id, name FROM mycode_items;
CREATE SQL SECURITY INVOKER VIEW mycode_v_invoker AS SELECT id, name FROM mycode_items;
CREATE ALGORITHM = MERGE VIEW mycode_v_merge AS SELECT id FROM mycode_items WHERE qty > 0 WITH LOCAL CHECK OPTION;
CREATE ALGORITHM = TEMPTABLE SQL SECURITY INVOKER VIEW mycode_v_columns (`a AS b`, `c``d`) AS SELECT id, name FROM mycode_items;
CREATE VIEW mycode_v_union (x, y) AS SELECT id, name FROM mycode_items UNION SELECT 1, 'x';
CREATE DEFINER = `we``ird`@`lo``cal` VIEW `mycode_v AS x` AS SELECT 'CREATE DEFINER=`a`@`b` VIEW `v` AS ' AS c;

SET collation_connection = latin1_swedish_ci;
CREATE VIEW mycode_v_latin1 AS SELECT LENGTH('é') AS bytes, 'é' AS letter;
SET NAMES utf8mb4;

-- A binary string that is not text: the servers print its bytes as they are
CREATE VIEW mycode_v_bytes AS SELECT HEX(_binary X'00FF275C1A' & _binary X'F0F0F0F0F0') AS masked, 'é' AS letter;

-- A table with the name of the database: its columns look like tables after the FROM of EXTRACT and TRIM

SET @sql = CONCAT('CREATE TABLE `', DATABASE(), '` (id INT, name VARCHAR(9), created_at DATETIME)');
PREPARE statement FROM @sql;
EXECUTE statement;
SET @sql = CONCAT('CREATE VIEW mycode_v_table_named_like_database AS SELECT id, (SELECT MAX(i.id) FROM mycode_dates i WHERE EXTRACT(YEAR FROM `',
  DATABASE(), '`.created_at) = 2020 AND TRIM(LEADING ''x'' FROM `', DATABASE(), '`.name) = i.name) AS latest FROM `', DATABASE(), '`');
CREATE TABLE mycode_dates (id INT, name VARCHAR(9), created_at DATETIME);
PREPARE statement FROM @sql;
EXECUTE statement;

-- and after SELECT STRAIGHT_JOIN: without the qualifier, id is a column of both tables

SET @sql = CONCAT('CREATE VIEW mycode_v_straight_join AS SELECT STRAIGHT_JOIN `', DATABASE(), '`.id FROM `', DATABASE(), '` STRAIGHT_JOIN mycode_dates');
PREPARE statement FROM @sql;
EXECUTE statement;

-- A text that reads like a FROM is not one: these two views would need each other

SET @sql = CONCAT('CREATE VIEW mycode_v_text AS SELECT ''from `', DATABASE(), '`.`mycode_v_a_reads_text`'' AS text');
PREPARE statement FROM @sql;
EXECUTE statement;
CREATE VIEW mycode_v_a_reads_text AS SELECT text FROM mycode_v_text;

-- A view calls a function, a function reads a view

DELIMITER $$

CREATE FUNCTION mycode_f_count_items() RETURNS INT READS SQL DATA
  RETURN (SELECT COUNT(*) FROM mycode_v_plain)$$
CREATE FUNCTION mycode_f_label(x INT) RETURNS VARCHAR(20) CHARACTER SET latin1 DETERMINISTIC
  RETURN CONCAT('#', x)$$
CREATE VIEW mycode_v_a_calls_function AS SELECT mycode_f_label(id) AS label, mycode_f_count_items() AS total FROM mycode_v_plain$$

-- Both servers print a function with the database the statement names it with
SET @sql = CONCAT('CREATE VIEW mycode_v_qualified_function AS SELECT `', DATABASE(), '`.mycode_f_label(id) AS label FROM mycode_items')$$
PREPARE qualified FROM @sql$$
EXECUTE qualified$$

-- Characteristics and definers

CREATE DEFINER = 'o`dd'@'h`ost' PROCEDURE mycode_p_characteristics(IN a INT, OUT b INT, INOUT c VARCHAR(10) CHARACTER SET latin1)
  READS SQL DATA
  SQL SECURITY INVOKER
  COMMENT 'it''s; a \\ comment -- END;'
BEGIN
  SELECT 'CREATE DEFINER=`a`@`b` PROCEDURE' INTO c;
END$$

-- A function and a procedure of the same name

CREATE FUNCTION mycode_same_name() RETURNS INT NO SQL RETURN 1$$
CREATE PROCEDURE mycode_same_name() SELECT 1$$

-- Bodies a statement splitter gets wrong

CREATE PROCEDURE mycode_p_strings()
BEGIN
  SELECT 'END;', "END;", 'a''; END;', 'b\'; END;', "c\"; END;", "d""; END;", '\\';
  SELECT 'line one;
END;
BEGIN
line three;';
  SELECT '$$ // DELIMITER ;', 'é 😀;', `end`, begin, end FROM mycode_items;
END$$

CREATE PROCEDURE mycode_p_comments()
BEGIN
  -- it's a comment; END;
  # it's another; BEGIN
  /* it's a third; END;
     END */
  SELECT 1; -- after; END
  SELECT 5--1; SELECT 2 /* ' */ ; # "
END$$

CREATE PROCEDURE mycode_p_blocks(n INT)
outer_block: BEGIN
  DECLARE done INT DEFAULT FALSE;
  DECLARE i INT DEFAULT 0;
  DECLARE v VARCHAR(100);
  DECLARE items CURSOR FOR SELECT name FROM mycode_items;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET done = TRUE;
  BEGIN END;
  inner_block: BEGIN
    IF n IS NULL THEN LEAVE outer_block; ELSEIF n = 0 THEN SET v = REPEAT('x;', 3); ELSE SET v = IF(n > 1, 'many;', 'one'); END IF;
  END inner_block;
  CASE n WHEN 1 THEN SELECT 1; WHEN 2 THEN BEGIN SELECT 2; END; ELSE BEGIN END; END CASE;
  CASE WHEN n > 5 THEN SELECT CASE WHEN n > 6 THEN 'a' ELSE 'b' END; ELSE SELECT CASE n WHEN 1 THEN 2 END AS `end`; END CASE;
  counting: LOOP
    SET i = i + 1;
    IF i < 3 THEN ITERATE counting; END IF;
    LEAVE counting;
  END LOOP counting;
  REPEAT SET i = i - 1; UNTIL i <= 0 END REPEAT;
  WHILE i < 2 DO SET i = i + 1; END WHILE;
  OPEN items;
  reading: LOOP
    FETCH items INTO v;
    IF done THEN LEAVE reading; END IF;
  END LOOP;
  CLOSE items;
  DROP TEMPORARY TABLE IF EXISTS mycode_scratch;
END outer_block$$

CREATE PROCEDURE mycode_p_one_line() begin select 1; select 2; end$$

-- REPEAT and FOR open a block in one place, and belong to an expression in another

CREATE PROCEDURE mycode_p_repeat_parenthesis(n INT)
BEGIN
  REPEAT (SELECT 1); SET n = n - 1; UNTIL n <= 0 END REPEAT;
  SELECT REPEAT('x;', 3);
END$$
CREATE FUNCTION mycode_f_substring(x VARCHAR(20)) RETURNS INT DETERMINISTIC
BEGIN
  IF SUBSTRING(x FROM 1 FOR 2) IN ('a;', 'b;') THEN RETURN 1; END IF;
  RETURN 0;
END$$

-- Bodies of one statement, without BEGIN

CREATE FUNCTION mycode_f_case(n INT) RETURNS VARCHAR(10) DETERMINISTIC
  RETURN CASE WHEN n = 1 THEN 'one;' ELSE 'END;' END$$
CREATE FUNCTION mycode_f_if(n INT) RETURNS INT DETERMINISTIC
  IF n > 1 THEN RETURN 1; ELSE RETURN 2; END IF$$
CREATE PROCEDURE mycode_p_while(n INT) WHILE n > 0 DO SET n = n - 1; END WHILE$$
CREATE PROCEDURE mycode_p_repeat(n INT) REPEAT (SELECT 1); SET n = n - 1; UNTIL n <= 0 END REPEAT$$
CREATE TABLE mycode_spans (begin INT, end INT)$$
CREATE PROCEDURE mycode_p_begin_column() SELECT begin FROM mycode_spans WHERE end IS NULL ORDER BY begin LIMIT 1$$
CREATE FUNCTION mycode_f_begin_column() RETURNS INT READS SQL DATA RETURN (SELECT MAX(begin) FROM mycode_spans GROUP BY end LIMIT 1)$$
CREATE TRIGGER mycode_t_begin_column AFTER INSERT ON mycode_dates FOR EACH ROW UPDATE mycode_spans SET begin = begin + 1 ORDER BY begin$$
CREATE FUNCTION mycode_f_line_comment() RETURNS INT NO SQL RETURN 1 -- one; END
$$
CREATE FUNCTION mycode_f_hash_comment() RETURNS INT NO SQL RETURN 2 # two
$$
CREATE FUNCTION mycode_f_comment_after_lines() RETURNS VARCHAR(20) NO SQL RETURN 'a
b' -- it's done; END
$$
CREATE FUNCTION mycode_f_block_comment() RETURNS INT NO SQL RETURN 3 /* three; */$$

-- Under another sql_mode the same text means something else

SET sql_mode = 'ANSI_QUOTES,PIPES_AS_CONCAT,NO_BACKSLASH_ESCAPES'$$
CREATE FUNCTION mycode_f_ansi("x;y" INT) RETURNS VARCHAR(100) DETERMINISTIC RETURN "x;y" || '\' || ';'$$
CREATE PROCEDURE mycode_p_ansi()
BEGIN
  DECLARE "a\" VARCHAR(10) DEFAULT 'C:\';
  SELECT "a\" || 'D:\', 'it''s;\';
END$$
CREATE VIEW mycode_v_ansi AS SELECT "name" || '\' AS "x" FROM "mycode_items"$$
CREATE TRIGGER mycode_t_ansi BEFORE DELETE ON "mycode_items" FOR EACH ROW SET @deleted = OLD."name" || '\;'$$
CREATE EVENT mycode_e_ansi ON SCHEDULE EVERY 1 DAY STARTS '2030-01-01 00:00:00' DO INSERT INTO "mycode_items" (id, name) VALUES (1, '\')$$
CREATE PROCEDURE mycode_p_unescaped_comment(IN a ENUM('COMMENT ''x''')) COMMENT 'C:\dir ''x''
second line' SELECT 'COMMENT ''y'''$$
CREATE EVENT mycode_e_unescaped_comment ON SCHEDULE EVERY 1 DAY STARTS '2030-01-01 00:00:00' COMMENT 'C:\' DO SELECT 1$$
SET sql_mode = ''$$
CREATE PROCEDURE mycode_p_lenient() INSERT INTO mycode_items (id, qty) VALUES (1, 'not a number')$$
SET sql_mode = 'ALLOW_INVALID_DATES'$$
CREATE FUNCTION mycode_f_invalid_dates() RETURNS DATE NO SQL RETURN '2020-02-31'$$
SET sql_mode = DEFAULT$$

-- Literals take the character set of the connection

SET collation_connection = latin1_swedish_ci$$
CREATE FUNCTION mycode_f_latin1() RETURNS INT NO SQL RETURN LENGTH('é')$$
CREATE TRIGGER mycode_t_latin1 BEFORE UPDATE ON mycode_items FOR EACH ROW SET NEW.qty = LENGTH('é')$$
CREATE EVENT mycode_e_latin1 ON SCHEDULE EVERY 1 DAY STARTS '2030-01-01 00:00:00' DO UPDATE mycode_items SET qty = LENGTH('é')$$
SET collation_connection = utf8mb3_general_ci$$
CREATE FUNCTION mycode_f_utf8mb3() RETURNS INT NO SQL RETURN LENGTH('é')$$

-- and so do comparisons take its collation: 0 under this one, 1 under every default

SET collation_connection = utf8mb4_bin$$
CREATE FUNCTION mycode_f_binary() RETURNS INT NO SQL RETURN 'a' = 'A'$$
CREATE VIEW mycode_v_binary AS SELECT 'a' = 'A' AS same$$
SET NAMES utf8mb4$$

-- Names and comments that came over a latin1 connection, which the servers print in the wrong character set

SET character_set_client = latin1$$
CREATE FUNCTION `mycode_f_é`(`a é` INT) RETURNS INT NO SQL COMMENT 'é ''q''' RETURN LENGTH('é')$$
CREATE EVENT `mycode_e_é` ON SCHEDULE EVERY 1 DAY STARTS '2030-01-01 00:00:00' COMMENT 'é' DO SELECT 'é'$$
SET NAMES utf8mb4$$

-- Characters outside utf8mb3, which information_schema and a dump over a latin1 connection lose

CREATE FUNCTION mycode_f_emoji() RETURNS VARCHAR(20) CHARACTER SET utf8mb4 NO SQL RETURN 'é 😀'$$
CREATE VIEW mycode_v_emoji AS SELECT 'é 😀' AS text$$
CREATE TRIGGER mycode_t_emoji BEFORE INSERT ON mycode_items FOR EACH ROW SET @emoji = 'é 😀'$$
CREATE EVENT mycode_e_emoji ON SCHEDULE EVERY 1 DAY STARTS '2030-01-01 00:00:00' DO UPDATE mycode_items SET name = 'é 😀'$$
CREATE FUNCTION mycode_f_introducer() RETURNS VARCHAR(20) NO SQL RETURN HEX(_latin1'é')$$

-- Triggers fire in ACTION_ORDER, not in name or creation order

CREATE TRIGGER mycode_t_c AFTER INSERT ON mycode_items FOR EACH ROW BEGIN SET @fired = CONCAT(@fired, 'c;'); END$$
CREATE TRIGGER mycode_t_b AFTER INSERT ON mycode_items FOR EACH ROW PRECEDES mycode_t_c SET @fired = CONCAT(@fired, 'b;') -- b
$$
CREATE TRIGGER mycode_t_a AFTER INSERT ON mycode_items FOR EACH ROW FOLLOWS mycode_t_b
trigger_block: BEGIN
  IF NEW.id IS NULL THEN LEAVE trigger_block; END IF;
  SET @fired = CONCAT(@fired, 'a;');
END trigger_block$$

-- Events

CREATE EVENT mycode_e_every ON SCHEDULE EVERY 1 DAY DO DELETE FROM mycode_items$$
CREATE EVENT mycode_e_window ON SCHEDULE EVERY '1:30' HOUR_MINUTE STARTS '2030-01-01 00:00:00' ENDS '2031-01-01 00:00:00'
  ON COMPLETION PRESERVE DISABLE COMMENT 'it''s; a \\ comment' DO
BEGIN
  DELETE FROM mycode_items WHERE qty = 0;
  UPDATE mycode_items SET name = 'END;';
END$$
CREATE EVENT mycode_e_ended ON SCHEDULE EVERY 1 HOUR STARTS '2019-01-01 00:00:00' ENDS '2020-01-01 00:00:00' ON COMPLETION PRESERVE DO SELECT 1$$
CREATE EVENT mycode_e_once ON SCHEDULE AT '2030-01-01 00:00:00' DO SELECT 1 -- once
$$
CREATE EVENT mycode_e_past ON SCHEDULE AT '2020-01-01 00:00:00' ON COMPLETION PRESERVE DO SELECT 1$$
CREATE EVENT mycode_e_replica ON SCHEDULE EVERY 1 WEEK DISABLE ON SLAVE DO SELECT 1$$
SET time_zone = '+05:00'$$
CREATE EVENT mycode_e_zone ON SCHEDULE AT '2030-06-01 12:00:00' DO SELECT NOW()$$
CREATE EVENT mycode_e_zone_every ON SCHEDULE EVERY 1 MONTH DO SELECT NOW()$$
SET time_zone = 'SYSTEM'$$

DELIMITER ;
