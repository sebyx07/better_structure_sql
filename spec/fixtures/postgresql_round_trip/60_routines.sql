-- Functions, procedures, aggregates and triggers. Names are chosen so alphabetical order is wrong where order matters.

-- Every function attribute pg_get_functiondef writes
CREATE FUNCTION routines_attributes(a integer, VARIADIC b text[] DEFAULT ARRAY['x', 'y''z']) RETURNS SETOF text
  LANGUAGE sql STABLE STRICT LEAKPROOF PARALLEL SAFE COST 7 ROWS 33
  SET work_mem = '8MB' SET search_path = public, pg_temp SET "DateStyle" = 'ISO, DMY'
  AS $$ SELECT 'x'::text $$;
CREATE FUNCTION routines_out(IN a integer, OUT b integer, INOUT c text, OUT d numeric(10,2))
  LANGUAGE plpgsql AS $$ BEGIN b := 1; END $$;
CREATE FUNCTION routines_table(a integer) RETURNS TABLE (id integer, "Label" text)
  LANGUAGE sql AS $$ SELECT 1, 'a' $$;
CREATE FUNCTION "routines ""Quoted"""("A b" integer) RETURNS integer LANGUAGE sql AS 'SELECT 1';
CREATE FUNCTION routines_window(anyelement, integer) RETURNS anyelement
  LANGUAGE internal WINDOW IMMUTABLE STRICT AS 'window_nth_value';
CREATE FUNCTION routines_c(integer) RETURNS bytea LANGUAGE c STRICT AS '$libdir/pgcrypto', 'pg_random_bytes';
CREATE FUNCTION z_routines_support(internal) RETURNS internal
  LANGUAGE internal STRICT AS 'generate_series_int4_support';
CREATE FUNCTION a_routines_supported(integer, integer) RETURNS SETOF integer
  LANGUAGE internal IMMUTABLE STRICT SUPPORT z_routines_support AS 'generate_series_int4';
CREATE PROCEDURE routines_procedure(INOUT a integer, b text DEFAULT 'q')
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$ BEGIN a := 1; COMMIT; END $$;

-- Argument defaults calling a function, a sequence and a table
CREATE FUNCTION z_routines_default() RETURNS integer LANGUAGE sql IMMUTABLE AS 'SELECT 5';
CREATE FUNCTION a_routines_default(x integer DEFAULT z_routines_default()) RETURNS integer LANGUAGE sql AS 'SELECT x';
CREATE SEQUENCE routines_seq;
CREATE FUNCTION routines_next(x bigint DEFAULT nextval('routines_seq')) RETURNS bigint LANGUAGE sql AS 'SELECT x';
CREATE TABLE routines_docs (id integer PRIMARY KEY, title text, "Sub title" text);
CREATE FUNCTION routines_size(x regclass DEFAULT 'routines_docs') RETURNS bigint LANGUAGE sql AS 'SELECT pg_relation_size(x)';

-- Bodies: SQL-standard ones, and text that looks like the end of a statement, a dollar quote or MySQL
CREATE FUNCTION routines_atomic(a integer) RETURNS integer LANGUAGE sql BEGIN ATOMIC SELECT a; SELECT a + 1; END;
CREATE FUNCTION routines_return(a integer) RETURNS text LANGUAGE sql RETURN a::text || ';';
CREATE PROCEDURE routines_empty() LANGUAGE sql BEGIN ATOMIC END;
CREATE FUNCTION routines_semicolon() RETURNS integer LANGUAGE sql AS 'SELECT 1;';
CREATE FUNCTION routines_line_comment() RETURNS integer LANGUAGE sql AS 'SELECT 1 -- done;';
CREATE FUNCTION routines_blank_lines() RETURNS text LANGUAGE plpgsql AS $$
BEGIN  


  -- Tables

  RETURN 'a


b';
END
$$;
CREATE FUNCTION routines_dollar() RETURNS text LANGUAGE sql AS 'SELECT $function$x$function$::text';
CREATE FUNCTION routines_definer() RETURNS text LANGUAGE sql AS $$ SELECT 'CREATE DEFINER=`root`@`localhost` PROCEDURE'::text $$;

-- Aggregates after the types and support functions they use
CREATE TYPE z_routines_state AS (total numeric, items bigint);
CREATE FUNCTION z_routines_step(state z_routines_state, value numeric) RETURNS z_routines_state
  LANGUAGE sql IMMUTABLE AS $$ SELECT ROW(state.total + value, state.items + 1)::z_routines_state $$;
CREATE FUNCTION z_routines_unstep(state z_routines_state, value numeric) RETURNS z_routines_state
  LANGUAGE sql IMMUTABLE AS $$ SELECT ROW(state.total - value, state.items - 1)::z_routines_state $$;
CREATE FUNCTION z_routines_combine(a z_routines_state, b z_routines_state) RETURNS z_routines_state
  LANGUAGE sql IMMUTABLE AS $$ SELECT ROW(a.total + b.total, a.items + b.items)::z_routines_state $$;
CREATE FUNCTION "z routines Final"(state z_routines_state, value numeric) RETURNS numeric
  LANGUAGE sql IMMUTABLE AS $$ SELECT state.total / NULLIF(state.items, 0) $$;
CREATE AGGREGATE a_routines_mean(value numeric) (
  SFUNC = z_routines_step, STYPE = z_routines_state, SSPACE = 64, INITCOND = '(0,0)',
  FINALFUNC = "z routines Final", FINALFUNC_EXTRA, FINALFUNC_MODIFY = SHAREABLE, COMBINEFUNC = z_routines_combine,
  MSFUNC = z_routines_step, MINVFUNC = z_routines_unstep, MSTYPE = z_routines_state, MSSPACE = 32, MINITCOND = '(0,0)',
  MFINALFUNC = "z routines Final", MFINALFUNC_EXTRA, MFINALFUNC_MODIFY = READ_WRITE, PARALLEL = SAFE
);
CREATE AGGREGATE a_routines_mean(integer) (SFUNC = int4pl, STYPE = integer);
CREATE AGGREGATE routines_count(*) (SFUNC = int8inc, STYPE = bigint, INITCOND = '0', PARALLEL = RESTRICTED);
CREATE AGGREGATE "routines Max"("the value" integer) (SFUNC = int4larger, STYPE = integer, SORTOP = >);
CREATE AGGREGATE routines_join(text) (SFUNC = textcat, STYPE = text, INITCOND = E'it''s \\ ;');
CREATE AGGREGATE routines_avg(numeric) (
  SFUNC = numeric_avg_accum, STYPE = internal, FINALFUNC = numeric_avg, COMBINEFUNC = numeric_avg_combine,
  SERIALFUNC = numeric_avg_serialize, DESERIALFUNC = numeric_avg_deserialize, PARALLEL = SAFE
);
CREATE FUNCTION routines_variadic_step(integer, VARIADIC integer[]) RETURNS integer LANGUAGE sql IMMUTABLE AS 'SELECT $1';
CREATE AGGREGATE routines_variadic(VARIADIC integer[]) (SFUNC = routines_variadic_step, STYPE = integer, INITCOND = '0');
CREATE AGGREGATE routines_percentile(double precision ORDER BY value anyelement) (
  SFUNC = ordered_set_transition, STYPE = internal, FINALFUNC = percentile_disc_final, FINALFUNC_EXTRA, FINALFUNC_MODIFY = READ_ONLY
);
CREATE AGGREGATE routines_rank(VARIADIC "any" ORDER BY VARIADIC "any") (
  SFUNC = ordered_set_transition_multi, STYPE = internal, FINALFUNC = rank_final, FINALFUNC_EXTRA, HYPOTHETICAL
);

-- An aggregate over a row type, one behind a function that needs a table, and objects using aggregates
CREATE FUNCTION z_routines_count_docs(bigint, routines_docs) RETURNS bigint LANGUAGE sql IMMUTABLE AS 'SELECT $1 + 1';
CREATE AGGREGATE a_routines_count_docs(routines_docs) (SFUNC = z_routines_count_docs, STYPE = bigint, INITCOND = '0');
CREATE FUNCTION z_routines_step_docs(bigint, integer) RETURNS bigint
  LANGUAGE sql BEGIN ATOMIC SELECT $1 + count(*) FROM routines_docs; END;
CREATE AGGREGATE a_routines_step_docs(integer) (SFUNC = z_routines_step_docs, STYPE = bigint);
CREATE FUNCTION a_routines_uses_aggregate() RETURNS bigint
  LANGUAGE sql BEGIN ATOMIC SELECT routines_count(*) FROM generate_series(1, 3); END;
CREATE VIEW a_routines_stats AS SELECT a_routines_count_docs(d.*) AS docs, "routines Max"(d.id) AS last_id FROM routines_docs d;

-- Triggers: column lists, conditions, transition tables, arguments, constraint triggers, views and partitions
CREATE FUNCTION routines_note() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN NULL; END $$;
CREATE TABLE routines_tags (id integer PRIMARY KEY);
CREATE TRIGGER "routines Columns" BEFORE UPDATE OF title, "Sub title" ON routines_docs FOR EACH ROW
  WHEN (OLD.title IS DISTINCT FROM NEW."Sub title" AND NEW.title <> 'x;') EXECUTE FUNCTION routines_note();
CREATE TRIGGER routines_transition AFTER UPDATE ON routines_docs REFERENCING OLD TABLE AS "Old" NEW TABLE AS new_rows
  FOR EACH STATEMENT EXECUTE FUNCTION routines_note('a''b', E'c\\d', '');
CREATE TRIGGER routines_truncate AFTER TRUNCATE ON routines_docs FOR EACH STATEMENT EXECUTE FUNCTION routines_note();
CREATE TRIGGER routines_builtin BEFORE UPDATE ON routines_docs FOR EACH ROW EXECUTE FUNCTION suppress_redundant_updates_trigger();
CREATE CONSTRAINT TRIGGER routines_constraint AFTER INSERT OR DELETE ON routines_docs FROM routines_tags
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION routines_note();
CREATE VIEW routines_titles AS SELECT id, title FROM routines_docs;
CREATE TRIGGER routines_instead INSTEAD OF INSERT OR UPDATE OR DELETE ON routines_titles FOR EACH ROW EXECUTE FUNCTION routines_note();
CREATE TRIGGER routines_after_view AFTER INSERT ON routines_titles FOR EACH STATEMENT EXECUTE FUNCTION routines_note();

CREATE TABLE routines_events (id integer, title text) PARTITION BY RANGE (id);
CREATE TABLE a_routines_events_low PARTITION OF routines_events FOR VALUES FROM (0) TO (10);
CREATE TABLE routines_events_high PARTITION OF routines_events FOR VALUES FROM (10) TO (20) PARTITION BY RANGE (id);
CREATE TABLE a_routines_events_rest PARTITION OF routines_events_high DEFAULT;
CREATE TRIGGER routines_row AFTER UPDATE OF title ON routines_events FOR EACH ROW WHEN (NEW.id > 1) EXECUTE FUNCTION routines_note();
CREATE TRIGGER routines_statement AFTER INSERT ON routines_events REFERENCING NEW TABLE AS new_rows
  FOR EACH STATEMENT EXECUTE FUNCTION routines_note();
CREATE CONSTRAINT TRIGGER routines_partition_constraint AFTER INSERT ON routines_events
  DEFERRABLE FOR EACH ROW EXECUTE FUNCTION routines_note();
CREATE TRIGGER routines_own BEFORE INSERT ON a_routines_events_low FOR EACH ROW EXECUTE FUNCTION routines_note();
CREATE TRIGGER routines_middle AFTER DELETE ON routines_events_high FOR EACH ROW EXECUTE FUNCTION routines_note();
ALTER TABLE ONLY a_routines_events_rest DISABLE TRIGGER routines_middle;
