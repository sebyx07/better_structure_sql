-- Collations, enums, composites, ranges and domains with everything their CREATE statements can say

CREATE COLLATION types_case_insensitive (provider = icu, locale = 'und-u-ks-level2', deterministic = false);
COMMENT ON COLLATION types_case_insensitive IS 'Replaces citext, it''s non-deterministic: a \ b';
CREATE COLLATION "types ""Libc""" (locale = 'C');
CREATE COLLATION types_libc_split (lc_collate = 'C', lc_ctype = 'POSIX');
CREATE TABLE types_accounts (
  email text COLLATE types_case_insensitive UNIQUE,
  code text COLLATE "types ""Libc"""
);

CREATE TYPE types_labels AS ENUM ('it''s', 'back\slash', 'say "hi"', '', 'a,b {c}', 'NULL', 'ünï');
CREATE TYPE types_empty_enum AS ENUM ();

CREATE TYPE types_empty_composite AS ();
CREATE TYPE types_collated_composite AS (
  plain text,
  "Exact" text COLLATE "C",
  email varchar(200) COLLATE types_case_insensitive,
  emails text[] COLLATE types_case_insensitive
);

CREATE TYPE types_span AS RANGE (subtype = integer);
CREATE TYPE types_named_range AS RANGE (subtype = integer, multirange_type_name = "types ""Many""");
CREATE TYPE types_range_with_a_name_so_long_that_its_multirange_gets_cut_off AS RANGE (subtype = integer);
CREATE TYPE types_span_with_a_name_so_long_that_its_multirange_gets_cut_off AS RANGE (subtype = integer);
CREATE TYPE types_text_range AS RANGE (subtype = text, subtype_opclass = text_pattern_ops, collation = types_case_insensitive);
CREATE FUNCTION types_time_diff(x time, y time) RETURNS float8 LANGUAGE sql IMMUTABLE STRICT
  AS $$ SELECT extract(epoch FROM (x - y)) $$;
CREATE TYPE types_time_range AS RANGE (subtype = time, subtype_diff = types_time_diff);

CREATE DOMAIN types_email AS text COLLATE types_case_insensitive DEFAULT 'a@b' NOT NULL CHECK (VALUE ~ '@');
CREATE DOMAIN types_work_email AS types_email;
CREATE DOMAIN types_exact_email AS types_email COLLATE "C" DEFAULT NULL;
CREATE DOMAIN types_label_list AS types_labels[] CHECK (cardinality(VALUE) < 5);
CREATE DOMAIN types_legacy_code AS varchar(10) CONSTRAINT types_code_present CHECK (VALUE <> '');
ALTER DOMAIN types_legacy_code ADD CONSTRAINT "types Code upper" CHECK (VALUE = upper(VALUE)) NOT VALID;
CREATE DOMAIN types_required AS integer CONSTRAINT types_must_be_given NOT NULL;
CREATE FUNCTION types_first_number() RETURNS integer LANGUAGE sql IMMUTABLE AS $$ SELECT 1 $$;
CREATE DOMAIN types_numbered AS integer DEFAULT types_first_number();
CREATE DOMAIN types_unnumbered AS types_numbered DEFAULT NULL;
-- CREATE DOMAIN copies the default of its base type, which these did not have or had another one
CREATE DOMAIN types_later_default AS integer;
CREATE DOMAIN types_before_default AS types_later_default CHECK (VALUE > 0);
ALTER DOMAIN types_later_default SET DEFAULT 5;
CREATE DOMAIN types_first_default AS types_later_default;
ALTER DOMAIN types_later_default SET DEFAULT 6;

-- Named like built-in objects, which an unqualified name finds first
CREATE COLLATION public.ucs_basic (locale = 'C');
COMMENT ON COLLATION public.ucs_basic IS 'Not the built-in one';
CREATE DOMAIN public.circle AS integer;
ALTER DOMAIN public.circle ADD CONSTRAINT types_radius CHECK (VALUE > 0) NOT VALID;
