-- Runs every command of a query with the columns kind, command and oid. Not every kind fits every object. What the server
-- refuses is not an error here: the counts of the rest are returned.
CREATE FUNCTION pg_temp.attempt(commands text, argument text) RETURNS TABLE (kind text, accepted bigint) LANGUAGE plpgsql AS $attempt$
DECLARE
  attempted record;
  done jsonb := '{}';
BEGIN
  FOR attempted IN EXECUTE commands USING argument LOOP
    BEGIN
      EXECUTE attempted.command;
      done := done || jsonb_build_object(attempted.kind, COALESCE((done ->> attempted.kind)::bigint, 0) + 1);
    EXCEPTION WHEN OTHERS THEN
      RAISE DEBUG '%: %', attempted.command, SQLERRM;
    END;
  END LOOP;
  RETURN QUERY SELECT key, value::bigint FROM jsonb_each_text(done) ORDER BY key;
END
$attempt$;

-- Creates what a dump leaves out, around everything it contains, in the schema 'bystander' or 'pg_temp'
CREATE FUNCTION pg_temp.surround(target text) RETURNS TABLE (kind text, accepted bigint) LANGUAGE plpgsql AS $surround$
BEGIN
  RETURN QUERY SELECT * FROM pg_temp.attempt($commands$
    WITH relation AS (
      SELECT c.oid, c.relkind, c.relispartition, c.oid::regclass::text AS name, format('%I.%I', $1, c.relname) AS namesake,
        format('%I.%I', $1, 'by_' || c.oid) AS other, format('public.%I', 'by_' || c.oid) AS neighbour
      FROM pg_class c
      WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p', 'v', 'm')
        AND NOT EXISTS (SELECT 1 FROM pg_depend WHERE classid = 'pg_class'::regclass AND objid = c.oid AND deptype = 'e')
    ), sequence AS (
      SELECT c.oid, c.oid::regclass::text AS name, format('nextval(%L::regclass)', c.oid::regclass) AS call,
        format('%I.%I', $1, 'by_' || c.oid) AS other, format('public.%I', 'by_' || c.oid) AS neighbour
      FROM pg_class c
      WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'S'
        AND NOT EXISTS (SELECT 1 FROM pg_depend WHERE classid = 'pg_class'::regclass AND objid = c.oid AND deptype IN ('e', 'i'))
    ), type AS (
      SELECT t.oid, format_type(t.oid, NULL) AS name, format('%I.%I', $1, 'by_' || t.oid) AS other
      FROM pg_type t
      WHERE t.typnamespace = 'public'::regnamespace AND t.typtype IN ('e', 'c', 'd', 'r') AND t.typrelid NOT IN (SELECT oid FROM pg_class WHERE relkind <> 'c')
    )
    -- In another schema, or temporary
    SELECT 'copy' AS kind, format('CREATE TABLE %s (LIKE %s INCLUDING ALL)', namesake, name) AS command, oid FROM relation WHERE relkind IN ('r', 'p')
    UNION ALL SELECT 'child', format('CREATE TABLE %s () INHERITS (%s)', other, name), oid FROM relation WHERE relkind = 'r' AND NOT relispartition
    UNION ALL SELECT 'partition', format('CREATE TABLE %s PARTITION OF %s DEFAULT', other, name), oid FROM relation WHERE relkind = 'p'
    UNION ALL SELECT 'view', format('CREATE VIEW %s AS SELECT * FROM %s', replace(other, 'by_', 'by_view_'), name), oid FROM relation
    UNION ALL SELECT 'foreign key', format('CREATE TABLE %s (%s, FOREIGN KEY (%s) REFERENCES %s (%s))', replace(other, 'by_', 'by_key_'),
        (SELECT string_agg(format('%I %s', attname, format_type(atttypid, atttypmod)), ', ' ORDER BY attnum) FROM pg_attribute WHERE attrelid = con.conrelid AND attnum = ANY (con.conkey)),
        keys, name, keys), relation.oid
      FROM relation
      JOIN pg_constraint con ON con.conrelid = relation.oid AND con.contype = 'p'
      CROSS JOIN LATERAL (SELECT string_agg(quote_ident(attname), ', ' ORDER BY attnum) AS keys FROM pg_attribute WHERE attrelid = con.conrelid AND attnum = ANY (con.conkey)) key
    UNION ALL SELECT 'default', format('CREATE TABLE %s (n bigint DEFAULT %s)', other, call), oid FROM sequence
    UNION ALL SELECT 'check', format('CREATE TABLE %s (n regclass CHECK (n <> %L::regclass))', replace(other, 'by_', 'by_check_'), name), oid FROM sequence
    UNION ALL SELECT 'sequence view', format('CREATE VIEW %s AS SELECT last_value FROM %s', replace(other, 'by_', 'by_view_'), name), oid FROM sequence
    UNION ALL SELECT 'domain', format('CREATE DOMAIN %s AS bigint DEFAULT %s', replace(other, 'by_', 'by_domain_'), call), oid FROM sequence
    UNION ALL SELECT 'function', format('CREATE FUNCTION %s() RETURNS bigint LANGUAGE sql BEGIN ATOMIC SELECT %s; END', other, call), oid FROM sequence
    UNION ALL SELECT 'column', format('CREATE TABLE %s (c %s)', other, name), oid FROM type
    -- In the dumped schema, of a kind that is not dumped
    UNION ALL SELECT 'foreign child', format('CREATE FOREIGN TABLE %s () INHERITS (%s) SERVER bystander', neighbour, name), oid
      FROM relation WHERE $1 = 'bystander' AND relkind = 'r' AND NOT relispartition
    UNION ALL SELECT 'foreign default', format('CREATE FOREIGN TABLE %s (n bigint DEFAULT %s) SERVER bystander', neighbour, call), oid FROM sequence WHERE $1 = 'bystander'
    UNION ALL SELECT 'member', format('CREATE TABLE %1$s (n bigint DEFAULT %2$s); ALTER EXTENSION plpgsql ADD TABLE %1$s', replace(neighbour, 'by_', 'by_member_'), call), oid
      FROM sequence WHERE $1 = 'bystander'
    UNION ALL SELECT 'member function', format('CREATE FUNCTION %1$s() RETURNS bigint LANGUAGE sql BEGIN ATOMIC SELECT %2$s; END; ALTER EXTENSION plpgsql ADD FUNCTION %1$s()',
        replace(neighbour, 'by_', 'by_member_'), call), oid FROM sequence WHERE $1 = 'bystander'
    UNION ALL SELECT 'member view', format('CREATE VIEW %1$s AS SELECT last_value FROM %2$s; ALTER EXTENSION plpgsql ADD VIEW %1$s', replace(neighbour, 'by_', 'by_member_view_'), name), oid
      FROM sequence WHERE $1 = 'bystander'
    UNION ALL SELECT 'statistics', format('CREATE STATISTICS bystander.by_%s ON %s FROM %s', oid,
        (SELECT string_agg(quote_ident(attname), ', ') FROM (SELECT attname FROM pg_attribute WHERE attrelid = relation.oid AND attnum > 0 AND NOT attisdropped ORDER BY attnum LIMIT 2) a), name), oid
      FROM relation WHERE $1 = 'bystander'
    ORDER BY kind, oid
  $commands$, target);
END
$surround$;

-- Changes every table that is dumped, which reaches the children, partitions and copies around it
CREATE FUNCTION pg_temp.change_tables() RETURNS TABLE (kind text, accepted bigint) LANGUAGE sql AS $change$
  SELECT * FROM pg_temp.attempt($commands$
    WITH relation AS (
      SELECT c.oid, c.oid::regclass::text AS name, 
        COALESCE(first.attname, 'none') AS first, COALESCE(optional.attname, 'none') AS optional
      FROM pg_class c
      LEFT JOIN LATERAL (SELECT attname FROM pg_attribute WHERE attrelid = c.oid AND attnum > 0 AND NOT attisdropped ORDER BY attnum LIMIT 1) first ON true
      LEFT JOIN LATERAL (SELECT attname FROM pg_attribute WHERE attrelid = c.oid AND attnum > 0 AND NOT attisdropped AND NOT attnotnull ORDER BY attnum LIMIT 1) optional ON true
      WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p')
        AND NOT EXISTS (SELECT 1 FROM pg_depend WHERE classid = 'pg_class'::regclass AND objid = c.oid AND deptype = 'e') AND $1 IS NULL
    )
    SELECT 'add column' AS kind, format('ALTER TABLE %s ADD COLUMN changed bigserial', name) AS command, oid FROM relation
    UNION ALL SELECT 'check', format('ALTER TABLE %s ADD CONSTRAINT changed_check CHECK (1 > 0) NOT VALID', name), oid FROM relation
    UNION ALL SELECT 'index', format('CREATE INDEX ON %s (%I)', name, first), oid FROM relation
    UNION ALL SELECT 'not null', format('ALTER TABLE %s ADD CONSTRAINT changed_not_null NOT NULL %I NOT VALID', name, optional), oid FROM relation
    ORDER BY kind, oid
  $commands$, NULL);
$change$;

-- What an option leaves out, around everything else that a dump contains
CREATE FUNCTION pg_temp.create_optional(option text) RETURNS TABLE (kind text, accepted bigint) LANGUAGE sql AS $create$
  SELECT * FROM pg_temp.attempt($commands$
    WITH object AS (
      SELECT c.oid, c.relkind, c.oid::regclass::text AS name, format('%L::regclass', c.oid::regclass) AS constant,
        quote_ident('by_a_' || c.oid) AS early, quote_ident('zz_by_' || c.oid) AS late
      FROM pg_class c
      WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p', 'v', 'm', 'S')
    ), optional AS (
      SELECT 'include_views' AS option, 'view' AS kind, format('CREATE VIEW %s AS SELECT * FROM %s', early, name) AS command, oid FROM object
      UNION ALL SELECT 'include_views', 'default', format('CREATE VIEW %s AS SELECT 1::bigint AS n; ALTER VIEW %1$s ALTER n SET DEFAULT nextval(%s)', late, constant), oid
        FROM object WHERE relkind = 'S'
      UNION ALL SELECT 'include_materialized_views', 'view', format('CREATE MATERIALIZED VIEW %s AS SELECT * FROM %s WITH NO DATA', early, name), oid FROM object
      UNION ALL SELECT 'include_materialized_views', 'index',
          format('CREATE MATERIALIZED VIEW %s AS SELECT 1 AS n, 2 AS m; CREATE INDEX ON %1$s (n) WHERE m <> %s::oid::bigint; CREATE STATISTICS %s ON n, (m = %2$s::oid::bigint) FROM %1$s',
            late, constant, 'by_statistics_' || oid), oid FROM object
      UNION ALL SELECT 'include_functions', 'function', format('CREATE FUNCTION %s() RETURNS bigint LANGUAGE sql BEGIN ATOMIC SELECT count(*) FROM %s; END', early, name), oid FROM object
      UNION ALL SELECT 'include_functions', 'argument', format('CREATE FUNCTION %s(n regclass DEFAULT %s) RETURNS regclass LANGUAGE sql AS %L', late, constant, 'SELECT n'), oid FROM object
      UNION ALL SELECT 'include_domains', 'domain', format('CREATE DOMAIN %s AS regclass DEFAULT %s CHECK (VALUE <> %2$s)', early, constant), oid FROM object
      UNION ALL SELECT 'include_custom_types', 'type', format('CREATE TYPE %s AS (part %s)', early, name), oid FROM object WHERE relkind <> 'S'
      UNION ALL SELECT 'include_sequences', 'sequence', format('CREATE SEQUENCE %s', early), oid FROM object
      UNION ALL SELECT 'include_rules', 'rule', format('CREATE RULE %s AS ON UPDATE TO %s DO ALSO SELECT %s', early, name, constant), oid FROM object
      UNION ALL SELECT 'include_policies', 'policy', format('CREATE POLICY %s ON %s USING (%s <> 0::oid)', early, name, constant), oid FROM object
      UNION ALL SELECT 'include_triggers', 'trigger', format('CREATE TRIGGER %s BEFORE UPDATE ON %s EXECUTE FUNCTION suppress_redundant_updates_trigger()', early, name), oid FROM object
      UNION ALL SELECT 'include_comments', 'comment', format('COMMENT ON %s %s IS %L',
          CASE relkind WHEN 'v' THEN 'VIEW' WHEN 'm' THEN 'MATERIALIZED VIEW' WHEN 'S' THEN 'SEQUENCE' ELSE 'TABLE' END, name, 'changed'), oid FROM object
    )
    SELECT kind, command, oid FROM optional WHERE option = $1 ORDER BY kind, oid
  $commands$, option);
$create$;

-- Drops what an option leaves out, unless something else needs it
CREATE FUNCTION pg_temp.drop_optional(option text) RETURNS TABLE (kind text, accepted bigint) LANGUAGE sql AS $drop$
  SELECT * FROM pg_temp.attempt($commands$
    WITH optional AS (
      SELECT CASE relkind WHEN 'v' THEN 'include_views' WHEN 'm' THEN 'include_materialized_views' ELSE 'include_sequences' END AS option,
        format('DROP %s %s', CASE relkind WHEN 'v' THEN 'VIEW' WHEN 'm' THEN 'MATERIALIZED VIEW' ELSE 'SEQUENCE' END, oid::regclass) AS command, oid
      FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('v', 'm', 'S')
      UNION ALL SELECT 'include_functions', format('DROP ROUTINE %s', oid::regprocedure), oid FROM pg_proc WHERE pronamespace = 'public'::regnamespace
      UNION ALL SELECT CASE typtype WHEN 'd' THEN 'include_domains' ELSE 'include_custom_types' END, format('DROP TYPE %s', format_type(oid, NULL)), oid
        FROM pg_type WHERE typnamespace = 'public'::regnamespace AND typtype IN ('d', 'e', 'c', 'r')
          AND typrelid NOT IN (SELECT oid FROM pg_class WHERE relkind <> 'c')
      UNION ALL SELECT 'include_rules', format('DROP RULE %I ON %s', rulename, ev_class::regclass), oid FROM pg_rewrite WHERE rulename <> '_RETURN' AND oid >= 16384
      UNION ALL SELECT 'include_policies', format('DROP POLICY %I ON %s', polname, polrelid::regclass), oid FROM pg_policy
      UNION ALL SELECT 'include_triggers', format('DROP TRIGGER %I ON %s', tgname, tgrelid::regclass), oid FROM pg_trigger WHERE NOT tgisinternal
      UNION ALL SELECT 'include_extensions', format('DROP EXTENSION %I', extname), oid FROM pg_extension
      UNION ALL SELECT 'include_comments', 'DELETE FROM pg_description WHERE objoid >= 16384', 0 WHERE EXISTS (SELECT 1 FROM pg_description WHERE objoid >= 16384)
    )
    SELECT 'dropped' AS kind, command, oid FROM optional
    WHERE option = $1
      -- PostgreSQL 14 also drops the generated columns that use it
      AND NOT EXISTS (
        SELECT 1 FROM pg_depend
        WHERE refobjid IN (optional.oid, (SELECT reltype FROM pg_class WHERE oid = optional.oid)) AND classid = 'pg_class'::regclass AND objsubid > 0 AND deptype = 'a'
      )
    ORDER BY oid DESC
  $commands$, option);
$drop$;
