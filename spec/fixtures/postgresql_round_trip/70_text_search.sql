-- Full text search: dictionaries, configurations and the generated column and indexes that use them

CREATE EXTENSION IF NOT EXISTS unaccent;

CREATE TEXT SEARCH CONFIGURATION search_english (COPY = english);
ALTER TEXT SEARCH CONFIGURATION search_english
  ALTER MAPPING FOR hword, hword_part, word WITH unaccent, english_stem;
ALTER TEXT SEARCH CONFIGURATION search_english DROP MAPPING FOR url, url_path;
COMMENT ON TEXT SEARCH CONFIGURATION search_english IS 'English, without accents';

CREATE TEXT SEARCH DICTIONARY search_stem (TEMPLATE = snowball, LANGUAGE = 'english', STOPWORDS = 'english');
CREATE TEXT SEARCH DICTIONARY search_plain (TEMPLATE = simple);
CREATE TEXT SEARCH DICTIONARY "Search ""Unaccent""" (TEMPLATE = unaccent, RULES = 'unaccent');
COMMENT ON TEXT SEARCH DICTIONARY "Search ""Unaccent""" IS 'It''s accent-free';
-- pg_depend does not record the dictionary its options name
CREATE TEXT SEARCH DICTIONARY a_search_thesaurus (TEMPLATE = thesaurus, DICTFILE = thesaurus_sample, DICTIONARY = search_stem);

-- One token type per dictionary list, the same dictionaries in another order, and no mapping at all
CREATE TEXT SEARCH CONFIGURATION "Search Mixed" (PARSER = "default");
ALTER TEXT SEARCH CONFIGURATION "Search Mixed" ADD MAPPING FOR word, int WITH a_search_thesaurus, search_stem;
ALTER TEXT SEARCH CONFIGURATION "Search Mixed" ADD MAPPING FOR asciiword WITH "Search ""Unaccent""", search_stem;
ALTER TEXT SEARCH CONFIGURATION "Search Mixed" ADD MAPPING FOR email WITH search_stem, "Search ""Unaccent""";
CREATE TEXT SEARCH CONFIGURATION search_unmapped (PARSER = "default");

-- Named like a configuration of pg_catalog, which hides it from bare references
CREATE TEXT SEARCH CONFIGURATION public.danish (COPY = search_english);
COMMENT ON TEXT SEARCH CONFIGURATION public.danish IS 'Not the one of pg_catalog';

CREATE TABLE search_articles (
  id bigserial PRIMARY KEY,
  title text NOT NULL,
  body text,
  document tsvector GENERATED ALWAYS AS (
    setweight(to_tsvector('search_english', title), 'A') || to_tsvector('search_english', coalesce(body, ''))
  ) STORED
);
CREATE INDEX index_search_articles_on_document ON search_articles USING gin (document);
CREATE INDEX index_search_articles_on_title ON search_articles USING gin (to_tsvector('public.danish', title));

-- An extension outside the public schema: CREATE SCHEMA rejects the name pg_catalog
CREATE EXTENSION IF NOT EXISTS tsm_system_rows WITH SCHEMA pg_catalog;

-- Sequences: descending, and unlogged since PostgreSQL 15 (a serial column follows its table)
CREATE SEQUENCE search_countdown_seq INCREMENT BY -1;
CREATE SEQUENCE search_small_countdown_seq AS smallint START WITH -10 INCREMENT BY -2 MINVALUE -100 CACHE 5 CYCLE;
CREATE UNLOGGED TABLE search_cache (id bigserial PRIMARY KEY, query text);
DO $$
BEGIN
  IF current_setting('server_version_num')::integer >= 150000 THEN
    EXECUTE 'CREATE UNLOGGED SEQUENCE search_unlogged_seq';
  END IF;
END
$$;
SELECT setval('search_countdown_seq', -41);
