-- requires server_version_num >= 190000
CREATE FUNCTION z_routines_v19_support(internal) RETURNS internal LANGUAGE internal STRICT AS 'int8inc_support';
CREATE AGGREGATE a_routines_v19_count("any") (SFUNC = int8inc_any, STYPE = bigint, INITCOND = '0', SUPPORT = z_routines_v19_support);
CREATE AGGREGATE routines_v19_built_in(*) (SFUNC = int8inc, STYPE = bigint, INITCOND = '0', SUPPORT = pg_catalog.int8inc_support);
