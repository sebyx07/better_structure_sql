-- Foreign tables are not dumped, so what they inherit is not compared. Nor is the key PostgreSQL adds for a partition of a
-- referenced table when that partition is in another schema.
-- connoinherit is only compared for checks, the one kind that can be declared NO INHERIT here. For the key of a
-- partition it says how the key came about, created by the key of the partitioned table or adopted from the
-- partition, and nothing reads it: such a table cannot have children that inherit the key.
-- The name of a key PostgreSQL adds per partition of a referenced table is left out: it is numbered in creation order.
-- And the columns of ON DELETE SET NULL (...) of a partition's key: PostgreSQL copies their numbers from the partitioned
-- table, which are other columns where the partition numbers its own differently.
-- PostgreSQL leaves the marks of an inherited check on a child when it drops the parent's column, and with it the
-- parent's check. No load can repeat that, so the parents that still have the check are counted instead.
SELECT 'constraint on ' || con.conrelid::regclass || ' domain=' || con.contypid::regtype || ' type=' || con.contype::text
       || ' name=' || CASE WHEN parent.conrelid = con.conrelid THEN 'per partition' ELSE con.conname END
       || ' valid=' || con.convalidated || ' local=' || (con.conislocal OR marked.inherited = 0) || ' inherited=' || marked.inherited
       || CASE WHEN con.contype = 'c' THEN ' no_inherit=' || con.connoinherit ELSE '' END
       || ' columns=' || coalesce((SELECT string_agg(a.attname, ',' ORDER BY key.position)
                                   FROM unnest(con.conkey) WITH ORDINALITY AS key (attnum, position)
                                   JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = key.attnum), '')
       || ' ' || CASE WHEN parent.oid IS NULL THEN pg_get_constraintdef(con.oid)
                      ELSE regexp_replace(pg_get_constraintdef(con.oid), '( ON DELETE SET \w+) \([^)]*\)', '\1 (...)') END
FROM pg_constraint con
LEFT JOIN pg_constraint parent ON parent.oid = con.conparentid
CROSS JOIN LATERAL (
  SELECT CASE WHEN con.contype <> 'c' THEN con.coninhcount
              ELSE (SELECT count(*) FROM pg_inherits i JOIN pg_constraint source ON source.conrelid = i.inhparent
                    WHERE i.inhrelid = con.conrelid AND source.contype = 'c' AND source.conname = con.conname AND NOT source.connoinherit)
         END AS inherited
) marked
WHERE con.connamespace = 'public'::regnamespace AND con.contype <> 'n'
  AND con.conrelid NOT IN (SELECT oid FROM pg_class WHERE relkind = 'f')
  AND (parent.conrelid IS DISTINCT FROM con.conrelid OR con.confrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace))
