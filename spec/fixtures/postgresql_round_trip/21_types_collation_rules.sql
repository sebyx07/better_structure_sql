-- requires server_version_num >= 160000
CREATE COLLATION types_ruled (provider = icu, locale = 'und', rules = '& a < ''-'' < b');
