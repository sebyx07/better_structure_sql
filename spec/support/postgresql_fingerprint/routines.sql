SELECT 'routine_options ' || p.oid::regprocedure::text || ' kind=' || p.prokind::text || ' language=' || l.lanname
       || ' result=' || coalesce(pg_get_function_result(p.oid), '') || ' arguments=' || pg_get_function_arguments(p.oid)
       || ' volatile=' || p.provolatile::text || ' parallel=' || p.proparallel::text || ' strict=' || p.proisstrict
       || ' definer=' || p.prosecdef || ' leakproof=' || p.proleakproof || ' cost=' || p.procost || ' rows=' || p.prorows
       || ' support=' || p.prosupport::text || ' config=' || coalesce(p.proconfig::text, '')
       || ' source=' || p.prosrc || ' library=' || coalesce(p.probin, '')
FROM pg_proc p
JOIN pg_language l ON l.oid = p.prolang
WHERE p.pronamespace = 'public'::regnamespace
UNION ALL
SELECT 'aggregate ' || a.aggfnoid::regprocedure::text || ' kind=' || a.aggkind::text || ' direct=' || a.aggnumdirectargs
       || ' transition=' || a.aggtransfn::text || ' final=' || a.aggfinalfn::text || ' combine=' || a.aggcombinefn::text
       || ' serial=' || a.aggserialfn::text || ' deserial=' || a.aggdeserialfn::text || ' moving=' || a.aggmtransfn::text
       || ' inverse=' || a.aggminvtransfn::text || ' moving_final=' || a.aggmfinalfn::text
       || ' extra=' || a.aggfinalextra || '/' || a.aggmfinalextra
       || ' modify=' || a.aggfinalmodify::text || '/' || a.aggmfinalmodify::text
       || ' sort=' || a.aggsortop::regoperator::text
       || ' state=' || a.aggtranstype::regtype::text || '/' || a.aggmtranstype::regtype::text
       || ' space=' || a.aggtransspace || '/' || a.aggmtransspace
       || ' initial=' || coalesce(quote_literal(a.agginitval), 'null') || '/' || coalesce(quote_literal(a.aggminitval), 'null')
FROM pg_aggregate a
JOIN pg_proc p ON p.oid = a.aggfnoid
WHERE p.pronamespace = 'public'::regnamespace
UNION ALL
SELECT 'trigger_clone ' || t.tgrelid::regclass::text || '.' || t.tgname || ' of ' || parent.tgrelid::regclass::text
FROM pg_trigger t
JOIN pg_trigger parent ON parent.oid = t.tgparentid
WHERE NOT t.tgisinternal AND t.tgrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace)
