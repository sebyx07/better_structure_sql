SELECT 'column ' || c.relname || '.' || a.attname || ' ' || format_type(a.atttypid, a.atttypmod)
       || ' notnull=' || a.attnotnull || ' identity=' || a.attidentity::text || ' generated=' || a.attgenerated::text
       || ' collation=' || a.attcollation::regcollation::text
       || ' default=' || coalesce(pg_get_expr(ad.adbin, ad.adrelid), '')
FROM pg_attribute a
JOIN pg_class c ON c.oid = a.attrelid
JOIN pg_namespace n ON n.oid = c.relnamespace
LEFT JOIN pg_attrdef ad ON ad.adrelid = a.attrelid AND ad.adnum = a.attnum
WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p', 'v', 'm', 'c') AND a.attnum > 0 AND NOT a.attisdropped
UNION ALL
SELECT 'index ' || pg_get_indexdef(i.indexrelid)
FROM pg_index i JOIN pg_class c ON c.oid = i.indrelid WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p', 'm')
UNION ALL
SELECT 'partition ' || c.relname || ' ' || coalesce(pg_get_expr(c.relpartbound, c.oid), '')
       || ' key=' || coalesce(pg_get_partkeydef(c.oid), '')
FROM pg_class c WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p')
UNION ALL
SELECT 'relation ' || c.relname || ' persistence=' || c.relpersistence::text
       || ' options=' || coalesce(array_to_string(c.reloptions, ','), '')
       || ' inherits=' || coalesce((SELECT string_agg(i.inhparent::regclass::text, ',' ORDER BY i.inhseqno)
                                    FROM pg_inherits i WHERE i.inhrelid = c.oid), '')
       -- INHERITS puts the parents' columns first, also those the parents got after the child was created (as pg_dump does)
       || ' local_columns=' || coalesce((SELECT string_agg(a.attname || ':' || a.attislocal || ':' || a.attinhcount, ','
                                                           ORDER BY CASE WHEN a.attinhcount > 0 AND NOT c.relispartition THEN a.attname END, a.attnum)
                                         FROM pg_attribute a WHERE a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped), '')
FROM pg_class c WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p')
UNION ALL
SELECT 'sequence ' || sequencename || ' ' || CASE WHEN identity.deptype IS NULL THEN data_type::text ELSE 'identity' END || ' ' || start_value || ' ' || increment_by || ' '
       || min_value || ' ' || max_value || ' ' || cache_size || ' ' || cycle
       || ' owned_by=' || coalesce((SELECT refobjid::regclass::text || '.' || attname || ':' || deptype::text
                                    FROM pg_depend JOIN pg_attribute ON attrelid = refobjid AND attnum = refobjsubid
                                    WHERE objid = (schemaname || '.' || quote_ident(sequencename))::regclass
                                      AND refclassid = 'pg_class'::regclass AND deptype <> 'n'), '')
FROM pg_sequences
-- The type of an identity sequence is not compared: LIKE ... INCLUDING IDENTITY always copies it as bigint, and the dump
-- (like pg_dump) repeats a type of its own only when the limits need it. The limits are compared
LEFT JOIN pg_depend identity ON identity.classid = 'pg_class'::regclass AND identity.deptype = 'i'
  AND identity.objid = (quote_ident(schemaname) || '.' || quote_ident(sequencename))::regclass
WHERE schemaname = 'public'
UNION ALL
SELECT 'trigger ' || pg_get_triggerdef(oid) || ' enabled=' || tgenabled::text FROM pg_trigger WHERE NOT tgisinternal
UNION ALL
SELECT 'routine ' || pg_get_functiondef(p.oid) FROM pg_proc p
WHERE p.pronamespace = 'public'::regnamespace AND p.prokind IN ('f', 'p')
UNION ALL
SELECT 'view ' || c.relname || ' ' || pg_get_viewdef(c.oid) FROM pg_class c
WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('v', 'm')
UNION ALL
SELECT 'enum ' || enumtypid::regtype::text || ' ' || string_agg(enumlabel, ',' ORDER BY enumsortorder)
FROM pg_enum GROUP BY enumtypid
UNION ALL
SELECT 'range ' || rngtypid::regtype::text || ' ' || rngsubtype::regtype::text FROM pg_range
UNION ALL
SELECT 'domain ' || t.typname || ' ' || format_type(t.typbasetype, t.typtypmod) || ' notnull=' || t.typnotnull
       || ' default=' || coalesce(pg_get_expr(t.typdefaultbin, 0), '')
FROM pg_type t WHERE t.typnamespace = 'public'::regnamespace AND t.typtype = 'd'
UNION ALL
SELECT 'comment ' || pg_describe_object(classoid, objoid, objsubid) || ' ' || description FROM pg_description d
WHERE d.classoid IN ('pg_class'::regclass, 'pg_proc'::regclass)
  AND (d.classoid <> 'pg_class'::regclass OR d.objoid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace))
  AND (d.classoid <> 'pg_proc'::regclass OR d.objoid IN (SELECT oid FROM pg_proc WHERE pronamespace = 'public'::regnamespace))
UNION ALL
SELECT 'extension ' || extname FROM pg_extension
