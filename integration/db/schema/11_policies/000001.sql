ALTER TABLE "public"."documents" ENABLE ROW LEVEL SECURITY;
ALTER TABLE "public"."documents" FORCE ROW LEVEL SECURITY;
CREATE POLICY "no_archived_updates" ON "public"."documents" AS RESTRICTIVE FOR UPDATE
  USING ((archived_at IS NULL))
  WITH CHECK (true);
CREATE POLICY "tenant_isolation" ON "public"."documents"
  USING ((tenant_id = (current_setting('app.tenant_id'::text, true))::integer));
COMMENT ON POLICY "tenant_isolation" ON "public"."documents" IS 'Set app.tenant_id at the start of a session';
