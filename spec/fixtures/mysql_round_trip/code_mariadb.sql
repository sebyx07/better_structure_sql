-- requires mariadb
-- Stored code only MariaDB has, for the mariadb client (keep comments: "mariadb --comments").
-- Everything here is prefixed mycode_.

CREATE SEQUENCE mycode_s_default;
CREATE SEQUENCE mycode_s_options START WITH 10 INCREMENT BY 5 MINVALUE 1 MAXVALUE 1000 NOCACHE CYCLE COMMENT = 'it''s; a sequence';
SELECT NEXTVAL(mycode_s_options);

CREATE TABLE mycode_logs (id INT PRIMARY KEY, name VARCHAR(100), qty INT);
CREATE VIEW mycode_v_next AS SELECT NEXTVAL(mycode_s_default) AS n, 'nextval(`x`.`y`)' AS text;

CREATE VIEW mycode_v_set_sequence AS SELECT SETVAL(mycode_s_default, 5) AS n, LASTVAL(mycode_s_default) AS last;

-- MariaDB names the dumped database everywhere in a view that reads JSON_TABLE or another database
CREATE TABLE mycode_documents (id INT PRIMARY KEY, name VARCHAR(100), body JSON);
CREATE VIEW mycode_v_json_table AS
  SELECT d.id, items.sku FROM mycode_documents d JOIN JSON_TABLE(d.body, '$[*]' COLUMNS (sku VARCHAR(20) PATH '$.sku')) items;
CREATE VIEW mycode_v_other_database AS
  SELECT mycode_documents.id, (SELECT MAX(id) FROM mycode_logs) AS last, t.ENGINE AS engine
  FROM mycode_documents JOIN information_schema.TABLES t ON t.TABLE_NAME = mycode_documents.name;

DELIMITER $$

-- The trigger's own text comes back from SHOW CREATE TRIGGER, with the database it was created in
CREATE TRIGGER /* c1; */ `mycode_t_quali``fied` -- it's c2;
  BEFORE /* c3 */ INSERT ON mycode_logs FOR EACH ROW SET NEW.name = 'mycode_logs.name FOR EACH ROW'$$
CREATE TRIGGER IF NOT EXISTS mycode_t_if_not_exists AFTER INSERT ON mycode_logs FOR EACH ROW SET @x = 1$$
EXECUTE IMMEDIATE CONCAT('CREATE TRIGGER ', DATABASE(), '.mycode_t_schema AFTER UPDATE ON `', DATABASE(), '` . mycode_logs FOR EACH ROW SET @x = 1')$$
EXECUTE IMMEDIATE CONCAT('CREATE TRIGGER ', DATABASE(), '/* it''s */./* a.b */mycode_t_schema_comment AFTER DELETE ON `', DATABASE(), '` -- c. d
  . /* e */ mycode_logs FOR EACH ROW SET @x = 1')$$
CREATE OR REPLACE TRIGGER mycode_t_replaced AFTER INSERT ON mycode_logs FOR EACH ROW SET @x = 1$$

CREATE AGGREGATE FUNCTION mycode_f_total(x INT) RETURNS INT
BEGIN
  DECLARE total INT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR NOT FOUND RETURN total;
  LOOP
    FETCH GROUP NEXT ROW;
    SET total = total + x;
  END LOOP;
END$$

CREATE PROCEDURE mycode_p_for()
BEGIN NOT ATOMIC
  FOR i IN 1..3 DO SELECT i; END FOR;
  FOR item IN (SELECT id FROM mycode_logs) DO
    SELECT item.id;
  END FOR;
  EXECUTE IMMEDIATE 'SELECT 1;';
END$$

SET sql_mode = ORACLE$$

CREATE PROCEDURE mycode_p_oracle(a IN INT, b OUT VARCHAR2) AS
  x VARCHAR2(10) := 'a;b';
  CURSOR c IS SELECT id FROM mycode_logs;
BEGIN
  <<counting>>
  FOR i IN 1..3 LOOP
    IF i = 2 THEN EXIT counting; END IF;
  END LOOP;
  b := x || "a";
EXCEPTION
  WHEN OTHERS THEN b := 'END;';
END;
$$

CREATE PACKAGE mycode_pkg COMMENT 'p; q' AS
  FUNCTION f1 RETURN INT;
  PROCEDURE p1(a INT);
END;
$$

CREATE PACKAGE BODY mycode_pkg AS
  v INT;
  FUNCTION f1 RETURN INT AS BEGIN RETURN 1; END;
  PROCEDURE p1(a INT) AS
    x INT;
  BEGIN
    SELECT a || 'x;';
  END;
BEGIN
  v := 1;
END;
$$

CREATE EVENT mycode_e_oracle ON SCHEDULE EVERY 1 DAY DO BEGIN NULL; END$$

SET sql_mode = DEFAULT$$

DELIMITER ;
