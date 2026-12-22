-- The comments of PostgreSQL itself, about 5000, have oids below 16384: naming all those objects would take most of the time
SELECT 'comment ' || i.type || ' ' || i.identity || ' ' || d.description
FROM pg_description d, pg_identify_object(d.classoid, d.objoid, d.objsubid) i
WHERE d.objoid >= 16384 AND (i.identity LIKE 'public.%' OR i.identity LIKE '% on public.%')
