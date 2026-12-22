SELECT 'row security ' || c.oid::regclass || ' enabled=' || c.relrowsecurity || ' forced=' || c.relforcerowsecurity
FROM pg_class c WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p')
UNION ALL
SELECT 'policy ' || p.polname || ' on ' || p.polrelid::regclass || ' permissive=' || p.polpermissive
       || ' command=' || p.polcmd::text
       || ' roles=' || (SELECT string_agg(DISTINCT role.oid || ':' || pg_get_userbyid(role.oid), ',')
                        FROM unnest(p.polroles) AS role(oid))
       || ' using=' || coalesce(pg_get_expr(p.polqual, p.polrelid), '')
       || ' check=' || coalesce(pg_get_expr(p.polwithcheck, p.polrelid), '')
       || ' comment=' || coalesce(obj_description(p.oid, 'pg_policy'), '')
FROM pg_policy p
UNION ALL
SELECT 'rule on ' || r.ev_class::regclass || ' enabled=' || r.ev_enabled::text || ' instead=' || r.is_instead
       || ' comment=' || coalesce(obj_description(r.oid, 'pg_rewrite'), '') || ' ' || pg_get_ruledef(r.oid)
FROM pg_rewrite r JOIN pg_class c ON c.oid = r.ev_class
WHERE c.relnamespace = 'public'::regnamespace AND r.ev_type <> '1'
