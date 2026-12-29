-- requires mysql >= 8.4
-- Foreign keys to columns without a unique key, which a database upgraded from MySQL 8.0 may have

CREATE TABLE mytables_84_parent (
  id int PRIMARY KEY, code int, region int, branch int,
  UNIQUE KEY mytables_84_unique (region, branch), KEY mytables_84_code (code),
  UNIQUE KEY mytables_84_expression (branch, (abs(code))),
  name varchar(20), KEY mytables_84_name (name), UNIQUE KEY mytables_84_prefix (name(5))
);
SET @saved_restriction = @@restrict_fk_on_non_standard_key, restrict_fk_on_non_standard_key = OFF;
CREATE TABLE mytables_84_child (
  id int PRIMARY KEY, code int, region int, branch int, parent_id int, name varchar(20),
  CONSTRAINT mytables_84_with_prefix FOREIGN KEY (name) REFERENCES mytables_84_parent (name),
  CONSTRAINT mytables_84_not_unique FOREIGN KEY (code) REFERENCES mytables_84_parent (code),
  CONSTRAINT mytables_84_part FOREIGN KEY (region) REFERENCES mytables_84_parent (region),
  CONSTRAINT mytables_84_with_expression FOREIGN KEY (branch) REFERENCES mytables_84_parent (branch),
  CONSTRAINT mytables_84_unique_key FOREIGN KEY (region, branch) REFERENCES mytables_84_parent (region, branch),
  CONSTRAINT mytables_84_primary_key FOREIGN KEY (parent_id) REFERENCES mytables_84_parent (id)
);

-- The table with such a column has a foreign key itself, and comes after the one that refers to it
CREATE TABLE mytables_84_z_parent (id int, CONSTRAINT mytables_84_z_fk FOREIGN KEY (id) REFERENCES mytables_84_parent (id));
CREATE TABLE mytables_84_grandchild (id int, CONSTRAINT mytables_84_of_foreign_key FOREIGN KEY (id) REFERENCES mytables_84_z_parent (id));
SET restrict_fk_on_non_standard_key = @saved_restriction;
