-- requires mysql >= 8.0.31
-- Views only MySQL changes when it creates them. Everything here is prefixed mycode_.

CREATE TABLE mycode_left (id INT PRIMARY KEY, name VARCHAR(9) NOT NULL);
CREATE TABLE mycode_right (id INT, name VARCHAR(9), qty INT);

-- MySQL 9 adds "is not null" to the right side, and again whenever the view is created
CREATE VIEW mycode_v_intersect AS SELECT id FROM mycode_left INTERSECT SELECT id FROM mycode_right;
CREATE VIEW mycode_v_intersect_two AS SELECT id, name FROM mycode_left INTERSECT SELECT id, name FROM mycode_right WHERE qty > 1;
CREATE VIEW mycode_v_except AS SELECT id FROM mycode_left EXCEPT SELECT qty + 1 FROM mycode_right WHERE id IS NOT NULL OR qty IS NOT NULL;
CREATE VIEW mycode_v_intersect_except AS SELECT id FROM mycode_left INTERSECT SELECT id FROM mycode_right EXCEPT SELECT 5;
