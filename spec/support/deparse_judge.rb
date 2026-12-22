# frozen_string_literal: true

require_relative 'postgresql_catalog'

# Asks the server whether stable_sql keeps the meaning of what the server prints
#
# Every text of the schema that stable_sql rewrites is loaded twice, as the server printed it and as it was
# rewritten. Both objects must have the same parse tree. That also shows implicit casts, which no text does.
# The fingerprint cannot find this: it spells both databases the way stable_sql does.
module DeparseJudge
  # Where an expression stood in the statement
  POSITIONS = / :(?:\w*location|stmt_len|\w*list_(?:start|end)) -?\d+/

  # One row per printed text. :prepare makes room for the object, "before || text || after" creates it again,
  # and :read returns its parse tree.
  TEXTS_SQL = <<~SQL
    WITH relation AS (
      SELECT c.*, c.oid AS id, c.oid::regclass::text AS quoted FROM pg_class c WHERE c.relnamespace = 'public'::regnamespace
    ), expression AS (
      SELECT ad.*, a.attname, a.attgenerated, r.relname, r.quoted, r.id, r.relispartition, r.reloftype, format_type(a.atttypid, a.atttypmod) AS type,
             pg_get_expr(ad.adbin, ad.adrelid) AS text
      FROM pg_attrdef ad JOIN relation r ON r.id = ad.adrelid JOIN pg_attribute a ON a.attrelid = r.id AND a.attnum = ad.adnum
      WHERE a.attidentity = '' -- an inherited default next to an identity is never used
    )
    SELECT 'view' AS kind, relname AS name, rtrim(pg_get_viewdef(id), ';') AS text, NULL AS prepare,
           'CREATE VIEW public.deparse_judge AS ' AS before, '' AS after,
           'SELECT regexp_replace(ev_action::text, ''\\m'' || ev_class::oid || ''\\M'', ''own'', ''g'') FROM pg_rewrite WHERE ev_class = ''public.deparse_judge''::regclass' AS read
    FROM relation WHERE relkind IN ('v', 'm')
    UNION ALL
    SELECT CASE con.contype WHEN 'x' THEN 'exclusion' ELSE 'check' END, con.conname, pg_get_constraintdef(con.oid), NULL,
           format('ALTER TABLE %s ADD CONSTRAINT deparse_judge ', r.quoted), '',
           format('SELECT concat_ws('' '', con.conbin, i.indexprs, i.indpred) FROM pg_constraint con LEFT JOIN pg_index i ON i.indexrelid = con.conindid
                   WHERE con.conname = ''deparse_judge'' AND con.conrelid = %s', r.id)
    FROM pg_constraint con JOIN relation r ON r.id = con.conrelid
    WHERE con.contype IN ('c', 'x') AND con.conislocal
    UNION ALL
    SELECT 'domain check', con.conname, pg_get_constraintdef(con.oid), NULL,
           format('ALTER DOMAIN %s ADD CONSTRAINT deparse_judge ', con.contypid::regtype), CASE WHEN con.convalidated THEN ' NOT VALID' ELSE '' END,
           format('SELECT conbin FROM pg_constraint WHERE conname = ''deparse_judge'' AND contypid = %s', con.contypid)
    FROM pg_constraint con WHERE con.contype = 'c' AND con.contypid <> 0 AND con.connamespace = 'public'::regnamespace
    UNION ALL
    SELECT 'domain default', t.typname, pg_get_expr(t.typdefaultbin, 0), NULL, format('ALTER DOMAIN %s SET DEFAULT ', t.oid::regtype), '',
           format('SELECT typdefaultbin FROM pg_type WHERE oid = %s', t.oid)
    FROM pg_type t WHERE t.typtype = 'd' AND t.typdefaultbin IS NOT NULL AND t.typnamespace = 'public'::regnamespace
    UNION ALL
    SELECT 'index', r.relname, pg_get_indexdef(r.id), format('ALTER INDEX %s RENAME TO deparse_judge', r.quoted), '', '',
           format('SELECT concat_ws('' '', indexprs, indpred) FROM pg_index WHERE indexrelid = %L::regclass', r.quoted)
    FROM pg_index i JOIN relation r ON r.id = i.indexrelid
    WHERE (i.indexprs IS NOT NULL OR i.indpred IS NOT NULL) AND NOT EXISTS (SELECT 1 FROM pg_constraint con WHERE con.conindid = r.id)
    UNION ALL
    SELECT 'default', relname || '.' || attname, text, NULL, format('ALTER TABLE ONLY %s ALTER COLUMN %I SET DEFAULT ', quoted, attname), '',
           format('SELECT adbin FROM pg_attrdef WHERE adrelid = %s AND adnum = %s', id, adnum)
    FROM expression WHERE attgenerated = ''
    UNION ALL
    SELECT 'generated column', relname || '.' || attname, text, NULL,
           format('ALTER TABLE %s ADD COLUMN deparse_judge %s GENERATED ALWAYS AS (', quoted, type), ') STORED',
           format('SELECT ad.adbin FROM pg_attrdef ad JOIN pg_attribute a ON a.attrelid = ad.adrelid AND a.attnum = ad.adnum
                   WHERE ad.adrelid = %s AND a.attname = ''deparse_judge''', id)
    FROM expression WHERE attgenerated <> '' AND NOT relispartition AND reloftype = 0
    UNION ALL
    SELECT 'partition key', relname, pg_get_partkeydef(id), NULL, format('CREATE TABLE public.deparse_judge (LIKE %s) PARTITION BY ', quoted), '',
           'SELECT partexprs FROM pg_partitioned_table WHERE partrelid = ''public.deparse_judge''::regclass'
    FROM relation WHERE relkind = 'p'
    UNION ALL
    SELECT 'statistics', s.stxname, format('(%s)', expression), NULL,
           'CREATE STATISTICS public.deparse_judge ON ', format(' FROM %s', r.quoted),
           'SELECT stxexprs FROM pg_statistic_ext WHERE stxname = ''deparse_judge'' AND stxnamespace = ''public''::regnamespace'
    FROM pg_statistic_ext s JOIN relation r ON r.id = s.stxrelid CROSS JOIN LATERAL unnest(pg_get_statisticsobjdef_expressions(s.oid)) expression
    UNION ALL
    SELECT 'trigger', t.tgname, pg_get_triggerdef(t.oid), format('DROP TRIGGER %I ON %s', t.tgname, r.quoted), '', '',
           format('SELECT tgqual FROM pg_trigger WHERE tgname = %L AND tgrelid = %s', t.tgname, r.id)
    FROM pg_trigger t JOIN relation r ON r.id = t.tgrelid WHERE NOT t.tgisinternal AND t.tgparentid = 0
    UNION ALL
    SELECT 'policy', p.polname, pg_get_expr(clause.expression, p.polrelid), NULL,
           format('ALTER POLICY %I ON %s %s (', p.polname, r.quoted, clause.keyword), ')',
           format('SELECT %I FROM pg_policy WHERE oid = %s', clause.catalog_column, p.oid)
    FROM pg_policy p JOIN relation r ON r.id = p.polrelid
    CROSS JOIN LATERAL (VALUES (p.polqual, 'USING', 'polqual'), (p.polwithcheck, 'WITH CHECK', 'polwithcheck')) AS clause (expression, keyword, catalog_column)
    WHERE clause.expression IS NOT NULL
    UNION ALL
    SELECT 'rule', w.rulename, pg_get_ruledef(w.oid), format('DROP RULE %I ON %s', w.rulename, r.quoted), '', '',
           format('SELECT concat_ws('' '', ev_qual, ev_action) FROM pg_rewrite WHERE rulename = %L AND ev_class = %s', w.rulename, r.id)
    FROM pg_rewrite w JOIN relation r ON r.id = w.ev_class WHERE w.ev_type <> '1'
    UNION ALL
    SELECT 'routine', p.proname, pg_get_functiondef(p.oid), NULL, '', '',
           format('SELECT concat_ws('' '', prosrc, proargdefaults, prosqlbody) FROM pg_proc WHERE oid = %s', p.oid)
    FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.prokind <> 'a'
      AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_proc'::regclass AND d.objid = p.oid AND d.deptype IN ('e', 'i'))
    ORDER BY 1, 2, 3
  SQL

  module_function

  # @return [Array<Hash>] Rows of TEXTS_SQL whose text stable_sql changes
  def rewritten(connection)
    connection.select_all(TEXTS_SQL).reject { |row| PostgresqlCatalog.stable(connection, row['text']) == row['text'] }
  end

  # @param connection [ActiveRecord::ConnectionAdapters::AbstractAdapter] Database to judge, unchanged afterwards
  # @return [Array<String>] Texts that mean something else once they are rewritten
  def violations(connection)
    rewritten(connection).filter_map do |row|
      texts = [row['text'], PostgresqlCatalog.stable(connection, row['text'])]
      next if texts.map { |text| parsed(connection, row, text) }.uniq.one?

      "#{row['kind']} #{row['name']}: the server printed\n#{texts.first}\nand stable_sql made another expression of it\n#{texts.last}"
    end
  end

  # @return [String] Parse tree of the object created from the text
  def parsed(connection, row, text)
    tree = nil
    connection.transaction(requires_new: true) do
      connection.execute(row['prepare']) if row['prepare']
      connection.execute("#{row['before']}#{text}#{row['after']}")
      tree = connection.select_value("SELECT (#{row['read']})::text")
      raise ActiveRecord::Rollback
    end
    tree.gsub(POSITIONS, '')
  end
end
