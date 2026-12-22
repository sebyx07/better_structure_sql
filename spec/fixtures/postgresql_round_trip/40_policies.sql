-- Row level security and rewrite rules.
-- Roles belong to the server, so the policies here only name roles that every PostgreSQL server has.

CREATE TYPE policies_state AS ENUM ('draft', 'published');
CREATE TABLE policies_memberships (tenant_id integer NOT NULL, member name NOT NULL);
CREATE FUNCTION policies_is_member(tenant integer) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER AS
  $$ SELECT EXISTS (SELECT 1 FROM policies_memberships WHERE tenant_id = tenant AND member = session_user) $$;

CREATE TABLE policies_documents (
  id integer PRIMARY KEY,
  tenant_id integer NOT NULL,
  owner name NOT NULL DEFAULT CURRENT_USER,
  state policies_state NOT NULL DEFAULT 'draft',
  category varchar(20)
);
ALTER TABLE policies_documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE policies_documents FORCE ROW LEVEL SECURITY;
-- Sub-select on another table, function call, enum, IN list on a varchar column
CREATE POLICY tenant_rows ON policies_documents
  USING (tenant_id IN (SELECT m.tenant_id FROM policies_memberships m WHERE m.member = CURRENT_USER));
CREATE POLICY members_write ON policies_documents FOR INSERT TO PUBLIC WITH CHECK (policies_is_member(tenant_id));
CREATE POLICY published_only ON policies_documents AS RESTRICTIVE FOR SELECT TO pg_read_all_data, pg_monitor
  USING (state = 'published'::policies_state OR owner = CURRENT_USER);
CREATE POLICY known_categories ON policies_documents AS RESTRICTIVE FOR UPDATE
  USING (id > 0) WITH CHECK (tenant_id > 0 AND category IN ('news', 'it''s, (new)', 'a "quoted" one'));
CREATE POLICY owner_deletes ON policies_documents FOR DELETE TO CURRENT_USER USING (owner = CURRENT_USER);
COMMENT ON POLICY tenant_rows ON policies_documents IS 'Tenant''s own rows';

-- Enabled without a policy: nobody but the owner sees a row. Dormant policy: row level security is off.
CREATE TABLE policies_closed (id integer);
ALTER TABLE policies_closed ENABLE ROW LEVEL SECURITY;
CREATE TABLE "Policies ""Odd""" ("Id" integer);
CREATE POLICY "No clause; it's odd" ON "Policies ""Odd""";
CREATE TABLE policies_forced (id integer);
ALTER TABLE policies_forced FORCE ROW LEVEL SECURITY;

-- A partition has its own setting and policies
CREATE TABLE policies_events (id integer, region text) PARTITION BY LIST (region);
CREATE TABLE policies_events_eu PARTITION OF policies_events FOR VALUES IN ('eu');
CREATE TABLE policies_events_us PARTITION OF policies_events FOR VALUES IN ('us');
ALTER TABLE policies_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE policies_events_eu ENABLE ROW LEVEL SECURITY;
CREATE POLICY by_id ON policies_events USING (id BETWEEN 1 AND 99 AND region <> 'us');
CREATE POLICY by_id ON policies_events_eu FOR SELECT USING (id > 100);

-- Rules: conditional, several actions, NOTIFY, on a view, a partitioned table and a partition, every firing mode
CREATE TABLE policies_log (document_id integer, message text);
CREATE RULE log_insert AS ON INSERT TO policies_documents DO ALSO
  INSERT INTO policies_log VALUES (NEW.id, 'created; it''s new');
CREATE RULE keep_published AS ON DELETE TO policies_documents
  WHERE OLD.state = 'published' OR OLD.category IN ('news', 'legal') DO INSTEAD NOTHING;
-- PostgreSQL prints a BETWEEN followed by AND differently once its own output was loaded
CREATE RULE keep_first_ids AS ON DELETE TO policies_documents
  WHERE OLD.id BETWEEN 1 AND 99 AND OLD.tenant_id = 1 DO INSTEAD NOTHING;
CREATE RULE "Log Update" AS ON UPDATE TO policies_documents DO ALSO (
  INSERT INTO policies_log VALUES (NEW.id, 'changed');
  NOTIFY policies_changed
);
ALTER TABLE policies_documents ENABLE ALWAYS RULE log_insert;
ALTER TABLE policies_documents DISABLE RULE "Log Update";
COMMENT ON RULE keep_published ON policies_documents IS 'Published documents aren''t deleted';
CREATE RULE keep AS ON DELETE TO policies_events DO INSTEAD NOTHING;
CREATE RULE keep AS ON DELETE TO policies_events_eu DO INSTEAD NOTHING;
ALTER TABLE policies_events_eu ENABLE REPLICA RULE keep;

CREATE VIEW policies_drafts AS SELECT id, tenant_id FROM policies_documents WHERE state = 'draft';
CREATE RULE add_draft AS ON INSERT TO policies_drafts DO INSTEAD
  INSERT INTO policies_documents (id, tenant_id) VALUES (NEW.id, NEW.tenant_id)
  RETURNING policies_documents.id, policies_documents.tenant_id;
COMMENT ON RULE add_draft ON policies_drafts IS 'Makes the view writable';

-- A rule may read a view built on its own relation; the views still have to be created in dependency order
CREATE VIEW policies_z_titles AS SELECT id, category FROM policies_documents;
CREATE VIEW policies_a_categories AS SELECT category, count(*) AS total FROM policies_z_titles GROUP BY category;
CREATE RULE log_category AS ON INSERT TO policies_z_titles DO INSTEAD
  INSERT INTO policies_log SELECT total, category FROM policies_a_categories WHERE policies_a_categories.category = NEW.category;
