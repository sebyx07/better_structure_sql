SELECT 'text search dictionary ' || d.oid::regdictionary::text || ' template=' || t.tmplnamespace::regnamespace::text || '.' || t.tmplname
       || ' options=' || coalesce(d.dictinitoption, '') || ' comment=' || coalesce(obj_description(d.oid, 'pg_ts_dict'), '')
FROM pg_ts_dict d
JOIN pg_ts_template t ON t.oid = d.dicttemplate
WHERE d.dictnamespace <> 'pg_catalog'::regnamespace
UNION ALL
SELECT 'text search configuration ' || c.oid::regconfig::text || ' parser=' || p.prsnamespace::regnamespace::text || '.' || p.prsname
       || ' comment=' || coalesce(obj_description(c.oid, 'pg_ts_config'), '')
       || ' mappings=' || coalesce((SELECT string_agg(m.maptokentype || ':' || m.mapdict::regdictionary::text, ','
                                                      ORDER BY m.maptokentype, m.mapseqno)
                                    FROM pg_ts_config_map m WHERE m.mapcfg = c.oid), '')
FROM pg_ts_config c
JOIN pg_ts_parser p ON p.oid = c.cfgparser
WHERE c.cfgnamespace <> 'pg_catalog'::regnamespace
UNION ALL
SELECT 'extension ' || extname || ' schema=' || extnamespace::regnamespace::text FROM pg_extension
UNION ALL
SELECT 'sequence ' || relname || ' persistence=' || relpersistence::text
FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind = 'S'
