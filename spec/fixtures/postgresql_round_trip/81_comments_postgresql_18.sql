-- requires server_version_num >= 180000

-- NOT NULL is a constraint of its own: named by default or by the user, inherited, or of a domain
CREATE TABLE comments_not_null (id integer NOT NULL, code text CONSTRAINT "comments given" NOT NULL);
CREATE TABLE comments_not_null_child () INHERITS (comments_not_null);
CREATE DOMAIN comments_required AS text NOT NULL;
COMMENT ON CONSTRAINT comments_not_null_id_not_null ON comments_not_null IS 'default name';
COMMENT ON CONSTRAINT "comments given" ON comments_not_null IS 'given name';
COMMENT ON CONSTRAINT "comments given" ON comments_not_null_child IS 'inherited constraint';
COMMENT ON CONSTRAINT comments_required_not_null ON DOMAIN comments_required IS 'domain not null';
