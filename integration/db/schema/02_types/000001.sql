CREATE COLLATION "case_insensitive" (PROVIDER = icu, LOCALE = 'und-u-ks-level2', DETERMINISTIC = false);
COMMENT ON COLLATION "public"."case_insensitive" IS 'Compares text without regard to case';

CREATE TEXT SEARCH DICTIONARY "public"."document_stem" (TEMPLATE = "pg_catalog"."snowball", language = 'english', stopwords = 'english');

CREATE TEXT SEARCH CONFIGURATION "public"."document_search" (PARSER = "pg_catalog"."default");
ALTER TEXT SEARCH CONFIGURATION "public"."document_search"
  ADD MAPPING FOR "asciiword", "word"
  WITH "public"."document_stem";
ALTER TEXT SEARCH CONFIGURATION "public"."document_search"
  ADD MAPPING FOR "numword", "email", "url", "host", "sfloat", "version", "hword_numpart", "hword_part", "hword_asciipart", "numhword", "asciihword", "hword", "url_path", "file", "float", "int", "uint"
  WITH "pg_catalog"."simple";
COMMENT ON TEXT SEARCH CONFIGURATION "public"."document_search" IS 'English stems, other tokens as they are';

CREATE TYPE "address" AS ("street" character varying(255), "city" character varying(100), "state" character varying(2), "zip_code" character varying(10), "country" character varying(50));

CREATE TYPE "post_status" AS ENUM ('draft', 'published', 'archived');

CREATE TYPE "priority_level" AS ENUM ('low', 'medium', 'high', 'urgent');

CREATE TYPE "user_role" AS ENUM ('admin', 'moderator', 'user', 'guest');

CREATE DOMAIN "email_address" AS character varying(255) CONSTRAINT "email_address_check" CHECK (((VALUE)::text ~ '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+.[A-Z|a-z]{2,}$'::text));

CREATE DOMAIN "percentage" AS numeric(5,2) CONSTRAINT "percentage_check" CHECK (((VALUE >= (0)::numeric) AND (VALUE <= (100)::numeric)));

CREATE DOMAIN "positive_integer" AS integer CONSTRAINT "positive_integer_check" CHECK ((VALUE > 0));
