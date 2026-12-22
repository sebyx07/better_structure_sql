SELECT 'collation ' || c.collname || ' '
       || (to_jsonb(c) - '{oid,collname,collnamespace,collowner,collversion}'::text[])::text
       || ' comment=' || coalesce(obj_description(c.oid, 'pg_collation'), '')
FROM pg_collation c WHERE c.collnamespace = 'public'::regnamespace
UNION ALL
SELECT 'type ' || t.oid::regtype::text || ' ' || t.typtype::text || ' collation=' || t.typcollation::regcollation::text
       || ' default=' || coalesce(pg_get_expr(t.typdefaultbin, 0), '')
FROM pg_type t LEFT JOIN pg_class c ON c.oid = t.typrelid
WHERE t.typnamespace = 'public'::regnamespace AND t.typtype <> 'b' AND (t.typrelid = 0 OR c.relkind = 'c')
UNION ALL
SELECT 'enum labels ' || t.typname || ' ' || coalesce(json_agg(e.enumlabel ORDER BY e.enumsortorder)::text, '')
FROM pg_type t LEFT JOIN pg_enum e ON e.enumtypid = t.oid
WHERE t.typnamespace = 'public'::regnamespace AND t.typtype = 'e' GROUP BY t.typname
UNION ALL
SELECT 'range settings ' || r.rngtypid::regtype::text || ' multirange=' || r.rngmultitypid::regtype::text
       || ' opclass=' || o.opcname || ' collation=' || r.rngcollation::regcollation::text
       || ' canonical=' || r.rngcanonical::text || ' diff=' || r.rngsubdiff::text
FROM pg_range r JOIN pg_type t ON t.oid = r.rngtypid JOIN pg_opclass o ON o.oid = r.rngsubopc
WHERE t.typnamespace = 'public'::regnamespace
UNION ALL
SELECT 'domain constraint ' || contypid::regtype::text || ' ' || conname || ' ' || contype::text || ' valid=' || convalidated
FROM pg_constraint WHERE contypid <> 0 AND connamespace = 'public'::regnamespace
