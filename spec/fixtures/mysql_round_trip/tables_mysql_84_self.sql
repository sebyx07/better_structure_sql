-- requires mysql >= 8.4
-- A column that refers to itself. A file of its own: it is what makes the dump allow non-standard keys here

SET @saved_restriction = @@restrict_fk_on_non_standard_key, restrict_fk_on_non_standard_key = OFF;
CREATE TABLE mytables_84_self (
  tenant_id int NOT NULL, id int NOT NULL, parent_id int, PRIMARY KEY (tenant_id, id), KEY mytables_84_self_key (tenant_id, id),
  CONSTRAINT mytables_84_self_parent FOREIGN KEY (tenant_id, parent_id) REFERENCES mytables_84_self (tenant_id, id),
  CONSTRAINT mytables_84_self_same FOREIGN KEY (tenant_id, id) REFERENCES mytables_84_self (tenant_id, id)
);
SET restrict_fk_on_non_standard_key = @saved_restriction;
