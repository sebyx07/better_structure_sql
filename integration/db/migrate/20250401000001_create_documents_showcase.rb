# frozen_string_literal: true

# One object of every kind that is easy to lose in a dump: a collation, an aggregate, a text
# search dictionary and configuration, extended statistics, a replica identity, a rule, row
# level security, and a comment on each kind that can have one.
class CreateDocumentsShowcase < ActiveRecord::Migration[8.1]
  def up
    create_text_search
    create_documents
    create_aggregate
    create_archive_rule
    enable_row_level_security
    add_comments
  end

  def down
    execute <<~SQL
      DROP VIEW active_documents;
      DROP TABLE documents;
      DROP AGGREGATE total_length(text);
      DROP FUNCTION add_length(bigint, text);
      DROP TEXT SEARCH CONFIGURATION document_search;
      DROP TEXT SEARCH DICTIONARY document_stem;
      DROP COLLATION case_insensitive;
    SQL
  end

  private

  def create_text_search
    execute <<~SQL
      CREATE TEXT SEARCH DICTIONARY document_stem (TEMPLATE = snowball, Language = 'english', StopWords = 'english');
      CREATE TEXT SEARCH CONFIGURATION document_search (COPY = simple);
      ALTER TEXT SEARCH CONFIGURATION document_search
        ALTER MAPPING FOR asciiword, word WITH document_stem;
    SQL
  end

  def create_documents
    execute <<~SQL
      CREATE COLLATION case_insensitive (provider = icu, locale = 'und-u-ks-level2', deterministic = false);

      CREATE TABLE documents (
        id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
        tenant_id integer NOT NULL,
        region text NOT NULL,
        slug text COLLATE case_insensitive NOT NULL,
        title text NOT NULL,
        body text,
        archived_at timestamptz,
        search tsvector GENERATED ALWAYS AS
          (to_tsvector('public.document_search', title || ' ' || coalesce(body, ''))) STORED
      );
      CREATE UNIQUE INDEX index_documents_on_tenant_id_and_slug ON documents (tenant_id, slug);
      CREATE INDEX index_documents_on_search ON documents USING gin (search);

      ALTER TABLE documents REPLICA IDENTITY USING INDEX index_documents_on_tenant_id_and_slug;
      CREATE STATISTICS documents_tenant_region (ndistinct, dependencies) ON tenant_id, region FROM documents;
    SQL
  end

  def create_aggregate
    execute <<~SQL
      CREATE FUNCTION add_length(total bigint, value text) RETURNS bigint
        LANGUAGE sql IMMUTABLE AS $$ SELECT total + coalesce(length(value), 0) $$;
      CREATE AGGREGATE total_length(text) (SFUNC = add_length, STYPE = bigint, INITCOND = '0');
    SQL
  end

  # Deleting from the view archives the document
  def create_archive_rule
    execute <<~SQL
      CREATE VIEW active_documents AS
        SELECT id, tenant_id, slug, title FROM documents WHERE archived_at IS NULL;
      CREATE RULE archive_document AS ON DELETE TO active_documents
        DO INSTEAD UPDATE documents SET archived_at = now() WHERE id = OLD.id;
    SQL
  end

  def enable_row_level_security
    execute <<~SQL
      ALTER TABLE documents ENABLE ROW LEVEL SECURITY;
      ALTER TABLE documents FORCE ROW LEVEL SECURITY;
      CREATE POLICY tenant_isolation ON documents
        USING (tenant_id = current_setting('app.tenant_id', true)::integer);
      CREATE POLICY no_archived_updates ON documents AS RESTRICTIVE FOR UPDATE
        USING (archived_at IS NULL) WITH CHECK (true);
    SQL
  end

  def add_comments
    execute <<~SQL
      COMMENT ON COLLATION case_insensitive IS 'Compares text without regard to case';
      COMMENT ON TEXT SEARCH CONFIGURATION document_search IS 'English stems, other tokens as they are';
      COMMENT ON TABLE documents IS 'Documents of all tenants; each tenant''s session sees its own';
      COMMENT ON COLUMN documents.slug IS 'Unique per tenant, whatever its case';
      COMMENT ON STATISTICS documents_tenant_region IS 'A tenant uses few regions';
      COMMENT ON FUNCTION add_length(bigint, text) IS 'Step of total_length';
      COMMENT ON AGGREGATE total_length(text) IS 'Characters in all rows';
      COMMENT ON VIEW active_documents IS 'Delete from this view to archive a document';
      COMMENT ON RULE archive_document ON active_documents IS 'Archives instead of deleting';
      COMMENT ON POLICY tenant_isolation ON documents IS 'Set app.tenant_id at the start of a session';
    SQL
  end
end
