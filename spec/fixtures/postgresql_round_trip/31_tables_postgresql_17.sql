-- requires server_version_num >= 170000
-- Identity columns on partitioned tables, and children with their own generation expression.

CREATE TABLE tables_v17_identity (id bigint GENERATED ALWAYS AS IDENTITY, kind text) PARTITION BY LIST (kind);
CREATE TABLE tables_v17_identity_plain PARTITION OF tables_v17_identity FOR VALUES IN ('plain');
CREATE TABLE tables_v17_identity_order (kind text, id bigint NOT NULL);
ALTER TABLE tables_v17_identity ATTACH PARTITION tables_v17_identity_order FOR VALUES IN ('order');

CREATE TABLE tables_v17_generated (n integer, twice integer GENERATED ALWAYS AS (n * 2) STORED) PARTITION BY LIST (n);
CREATE TABLE tables_v17_generated_plain PARTITION OF tables_v17_generated FOR VALUES IN (1);
CREATE TABLE tables_v17_generated_own (n integer, twice integer GENERATED ALWAYS AS (n * 3) STORED);
ALTER TABLE tables_v17_generated ATTACH PARTITION tables_v17_generated_own FOR VALUES IN (2);

CREATE TABLE tables_v17_parent (n integer, twice integer GENERATED ALWAYS AS (n * 2) STORED);
CREATE TABLE tables_v17_child () INHERITS (tables_v17_parent);
ALTER TABLE ONLY tables_v17_child ALTER twice SET EXPRESSION AS (n * 4);

-- Parents whose expressions came to differ, over columns the other one does not have
CREATE TABLE tables_v17_two_a (n integer, twice integer GENERATED ALWAYS AS (1) STORED);
CREATE TABLE tables_v17_two_b (m integer, twice integer GENERATED ALWAYS AS (1) STORED);
CREATE TABLE tables_v17_two_child () INHERITS (tables_v17_two_a, tables_v17_two_b);
CREATE TABLE tables_v17_two_listed (twice integer GENERATED ALWAYS AS (9) STORED) INHERITS (tables_v17_two_a, tables_v17_two_b);
ALTER TABLE ONLY tables_v17_two_a ALTER twice SET EXPRESSION AS (n * 2);
ALTER TABLE ONLY tables_v17_two_b ALTER twice SET EXPRESSION AS (m * 3);
ALTER TABLE ONLY tables_v17_two_child ALTER twice SET EXPRESSION AS (n + m);
CREATE TABLE tables_v17_two_before () INHERITS (tables_v17_two_a);
CREATE TABLE tables_v17_two_z_after () INHERITS (tables_v17_two_a);
