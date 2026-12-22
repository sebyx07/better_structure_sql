SELECT 'view settings ' || c.relname || ' options=' || coalesce(array_to_string(c.reloptions, ','), '')
       || ' toast=' || coalesce(array_to_string(toast.reloptions, ','), '')
       || ' access_method=' || coalesce(am.amname, '')
       || ' clustered=' || coalesce((SELECT i.indexrelid::regclass::text FROM pg_index i WHERE i.indrelid = c.oid AND i.indisclustered), '')
FROM pg_class c
LEFT JOIN pg_class toast ON toast.oid = c.reltoastrelid
LEFT JOIN pg_am am ON am.oid = c.relam
WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('v', 'm')
UNION ALL
SELECT 'materialized view column ' || c.relname || '.' || a.attname || ' storage=' || a.attstorage::text
       || ' compression=' || a.attcompression::text || ' statistics=' || coalesce(NULLIF(a.attstattarget, -1)::text, '')
       || ' options=' || coalesce((SELECT string_agg(o, ',' ORDER BY o) FROM unnest(a.attoptions) o WHERE o NOT LIKE 'pg_attver=%'), '')
FROM pg_attribute a
JOIN pg_class c ON c.oid = a.attrelid
WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'm' AND a.attnum > 0
UNION ALL
SELECT 'materialized view statistics ' || pg_get_statisticsobjdef(s.oid) || ' target=' || coalesce(NULLIF(s.stxstattarget, -1)::text, '')
FROM pg_statistic_ext s
JOIN pg_class c ON c.oid = s.stxrelid
WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'm'
