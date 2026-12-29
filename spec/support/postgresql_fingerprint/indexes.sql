-- A partitioned index is valid once every partition has its index, which the parent of those shows. The mark itself
-- can be out of date: PostgreSQL does not update it when the partition without an index is detached.
SELECT 'index state ' || i.indexrelid::regclass::text || CASE WHEN c.relkind = 'p' THEN '' ELSE ' valid=' || i.indisvalid END
       || ' parent=' || coalesce((SELECT inh.inhparent::regclass::text FROM pg_inherits inh WHERE inh.inhrelid = i.indexrelid), '')
       || ' statistics_targets=' || coalesce((SELECT string_agg(a.attnum || ':' || a.attstattarget, ',' ORDER BY a.attnum)
                                              FROM pg_attribute a WHERE a.attrelid = i.indexrelid AND a.attstattarget >= 0), '')
FROM pg_index i
JOIN pg_class c ON c.oid = i.indrelid
WHERE c.relnamespace = 'public'::regnamespace
UNION ALL
-- The expressions are marked as deparsed text (PostgresqlCatalog.fingerprint) by hand: pg_get_statisticsobjdef prints
-- them without the parentheses stable_sql goes by
SELECT 'statistics ' || s.stxname || ' on ' || s.stxrelid::regclass::text || ' kinds=' || s.stxkind::text
       -- The columns of an inheritance child can have moved, see base.sql
       || ' columns=' || coalesce((SELECT string_agg(a.attname, ',' ORDER BY CASE WHEN EXISTS (
                                     SELECT 1 FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid
                                     WHERE i.inhrelid = s.stxrelid AND NOT c.relispartition) THEN a.attname END, a.attnum)
                                   FROM pg_attribute a WHERE a.attrelid = s.stxrelid AND a.attnum = ANY (s.stxkeys)), '')
       || ' expressions=' || coalesce(chr(1) || array_to_string(pg_get_statisticsobjdef_expressions(s.oid), '; ') || chr(2), '')
       || ' target=' || greatest(coalesce(s.stxstattarget, -1), -1)
       || ' comment=' || coalesce(obj_description(s.oid, 'pg_statistic_ext'), '')
FROM pg_statistic_ext s WHERE s.stxnamespace = 'public'::regnamespace
UNION ALL
-- Which key of a partitioned table a partition's key belongs to; constraints.sql has the rest
SELECT 'partition key ' || con.conrelid::regclass::text || ' ' || con.conname
       || ' parent=' || parent.conrelid::regclass::text || '.' || parent.conname
FROM pg_constraint con
JOIN pg_constraint parent ON parent.oid = con.conparentid AND parent.conrelid <> con.conrelid
WHERE con.contype = 'f' AND con.connamespace = 'public'::regnamespace
