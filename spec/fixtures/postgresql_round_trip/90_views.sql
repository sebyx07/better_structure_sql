-- Views and materialized views: options, column defaults, settings, indexes, statistics and their order

CREATE TABLE views_items (id integer PRIMARY KEY, status varchar(20), due date, amount numeric, active boolean);
CREATE TABLE views_log (item_id integer, note text);

-- Column names given as a list, renamed columns, options and column defaults
CREATE VIEW views_renamed (item, "The Status") AS SELECT id, status FROM views_items;
ALTER VIEW views_renamed RENAME COLUMN item TO "Item No";
CREATE VIEW views_checked WITH (security_barrier) AS
  SELECT id, status, amount FROM views_items WHERE amount > 0 WITH CASCADED CHECK OPTION;
ALTER VIEW views_checked ALTER COLUMN status SET DEFAULT 'it''s new', ALTER COLUMN amount SET DEFAULT 1 + 1;
CREATE VIEW views_local_check AS SELECT id FROM views_checked WHERE id < 100 WITH LOCAL CHECK OPTION;
CREATE VIEW views_without_columns AS SELECT FROM views_items;
CREATE RECURSIVE VIEW views_numbers (n) AS VALUES (1) UNION ALL SELECT n + 1 FROM views_numbers WHERE n < 100;

-- Rules are created after the views, so what they read says nothing about the order of the views
CREATE VIEW views_b_base AS SELECT id, status FROM views_items;
CREATE VIEW views_a_top AS SELECT id FROM views_b_base;
CREATE RULE views_update AS ON UPDATE TO views_b_base DO INSTEAD
  INSERT INTO views_log SELECT (SELECT max(id) FROM views_a_top), NEW.status;

-- Every setting of a materialized view; whether it has been populated is data
CREATE MATERIALIZED VIEW views_tuned (id, label, amount)
  WITH (fillfactor = 70, autovacuum_analyze_scale_factor = 0.05, toast.autovacuum_enabled = false) AS
  SELECT id, status::text, amount FROM views_items WITH NO DATA;
ALTER MATERIALIZED VIEW views_tuned
  ALTER COLUMN id SET STATISTICS 0, ALTER COLUMN id SET (n_distinct = -0.5),
  ALTER COLUMN label SET STORAGE EXTERNAL, ALTER COLUMN label SET COMPRESSION pglz;
CREATE UNIQUE INDEX "views Tuned" ON views_tuned (id) INCLUDE (label);
CREATE INDEX views_tuned_expression ON views_tuned (lower(label)) WITH (fillfactor = 50);
ALTER MATERIALIZED VIEW views_tuned CLUSTER ON "views Tuned";
CREATE STATISTICS views_tuned_statistics (dependencies) ON id, label FROM views_tuned;
CREATE STATISTICS views_tuned_expression_statistics ON (lower(label)) FROM views_tuned;
ALTER STATISTICS views_tuned_statistics SET STATISTICS 50;
COMMENT ON MATERIALIZED VIEW views_tuned IS 'it''s tuned';
COMMENT ON INDEX "views Tuned" IS 'Lookup';
COMMENT ON COLUMN views_tuned.label IS 'Label';

-- Functions that must exist first: for a column default, for an index, and for a query that runs when the view is created
CREATE MATERIALIZED VIEW views_z_source AS SELECT id FROM views_items;
CREATE FUNCTION views_count() RETURNS bigint LANGUAGE sql STABLE BEGIN ATOMIC SELECT count(*) FROM views_z_source; END;
CREATE FUNCTION views_bucket(integer) RETURNS bigint LANGUAGE sql IMMUTABLE BEGIN ATOMIC SELECT count(*) + $1 FROM views_items; END;
CREATE FUNCTION views_opaque_count() RETURNS bigint LANGUAGE sql STABLE AS 'SELECT count(*) FROM public.views_z_source';
CREATE FUNCTION views_calls_opaque() RETURNS bigint LANGUAGE sql STABLE AS 'SELECT public.views_opaque_count()';
CREATE VIEW views_a_defaults AS SELECT id FROM views_items;
ALTER VIEW views_a_defaults ALTER COLUMN id SET DEFAULT views_count();
CREATE MATERIALIZED VIEW views_a_atomic AS SELECT views_count() AS total;
CREATE MATERIALIZED VIEW views_a_opaque AS SELECT views_opaque_count() AS total;
CREATE MATERIALIZED VIEW views_a_two_steps AS SELECT views_calls_opaque() AS total;
CREATE MATERIALIZED VIEW views_a_indexed AS SELECT id FROM views_items;
CREATE INDEX views_a_indexed_bucket ON views_a_indexed (views_bucket(id));

-- A query that fails on empty tables: the load leaves the view empty, and the one that reads it
CREATE TABLE views_answers (correct boolean);
CREATE MATERIALIZED VIEW views_success_rate AS
  SELECT 100 * count(*) FILTER (WHERE correct) / count(*) AS percent FROM views_answers WITH NO DATA;
CREATE UNIQUE INDEX views_success_rate_percent ON views_success_rate (percent);
CREATE MATERIALIZED VIEW views_success_report AS SELECT percent FROM views_success_rate WITH NO DATA;
