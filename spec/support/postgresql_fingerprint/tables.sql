-- pg_attver is a version stamp the server writes on every column; it differs between databases.
SELECT 'column settings ' || a.attrelid::regclass || '.' || a.attname || ' storage=' || a.attstorage::text
       || ' compression=' || a.attcompression::text || ' statistics=' || coalesce(NULLIF(a.attstattarget, -1)::text, '')
       || ' options=' || coalesce((SELECT string_agg(option, ',' ORDER BY option) FROM unnest(a.attoptions) option
                                   WHERE option NOT LIKE 'pg_attver=%'), '')
       || ' inherited=' || a.attinhcount
FROM pg_attribute a
JOIN pg_class c ON c.oid = a.attrelid
WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p') AND a.attnum > 0 AND NOT a.attisdropped
UNION ALL
SELECT 'key ' || con.conrelid::regclass || ' ' || con.conname || ' ' || pg_get_constraintdef(con.oid)
       || ' options=' || coalesce(array_to_string(i.reloptions, ','), '') || ' cloned=' || (con.conparentid <> 0)
FROM pg_constraint con
JOIN pg_class i ON i.oid = con.conindid
WHERE con.connamespace = 'public'::regnamespace AND con.contype IN ('p', 'u', 'x')
UNION ALL
-- The generated name of an inherited not-null constraint depends on how the child was created.
-- One that no parent has any more is the child's own, though PostgreSQL still marks it as inherited
SELECT 'not null ' || con.conrelid::regclass || ' ' || pg_get_constraintdef(con.oid) || ' '
       || CASE WHEN NOT given.by_parent THEN con.conname WHEN con.conname LIKE '%\_not\_null' THEN 'inherited' ELSE con.conname || ' local=' || con.conislocal END
FROM pg_constraint con
JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = con.conkey[1]
CROSS JOIN LATERAL (
  SELECT EXISTS (
    SELECT 1 FROM pg_inherits i
    JOIN pg_attribute pa ON pa.attrelid = i.inhparent AND pa.attname = a.attname
    JOIN pg_constraint p ON p.conrelid = i.inhparent AND p.contype = 'n' AND NOT p.connoinherit AND p.conkey[1] = pa.attnum
    WHERE i.inhrelid = con.conrelid
  ) AS by_parent
) given
WHERE con.connamespace = 'public'::regnamespace AND con.contype = 'n' AND con.conrelid <> 0
  AND con.conrelid NOT IN (SELECT oid FROM pg_class WHERE relkind = 'f')
UNION ALL
SELECT 'table settings ' || c.relname || ' replica_identity=' || c.relreplident::text
       || coalesce(' using ' || (SELECT i.indexrelid::regclass::text FROM pg_index i WHERE i.indrelid = c.oid AND i.indisreplident), '')
       || coalesce(' cluster on ' || (SELECT i.indexrelid::regclass::text FROM pg_index i WHERE i.indrelid = c.oid AND i.indisclustered), '')
       || ' type=' || c.reloftype::regtype::text || ' access_method=' || coalesce(am.amname, '')
       || ' toast=' || coalesce(array_to_string(toast.reloptions, ','), '')
FROM pg_class c
LEFT JOIN pg_am am ON am.oid = c.relam
LEFT JOIN pg_class toast ON toast.oid = c.reltoastrelid
WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p')
