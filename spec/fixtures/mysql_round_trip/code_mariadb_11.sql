-- requires mariadb >= 11.8
-- Packages outside Oracle mode (MariaDB 10.11 rejects them). Everything here is prefixed mycode_.

CREATE TABLE mycode_totals (id INT PRIMARY KEY);

DELIMITER $$

CREATE PACKAGE mycode_pkg_plain
  FUNCTION f1() RETURNS INT;
END$$

CREATE PACKAGE BODY mycode_pkg_plain
  FUNCTION f1() RETURNS INT RETURN (SELECT COUNT(*) FROM mycode_totals);
END$$

DELIMITER ;
