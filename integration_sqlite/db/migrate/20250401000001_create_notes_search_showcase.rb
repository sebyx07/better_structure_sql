# frozen_string_literal: true

# A STRICT table and the FTS5 virtual table that indexes it, kept in step by triggers. SQLite
# creates the virtual table's own storage (notes_search_data, ...): a dump must leave that out.
class CreateNotesSearchShowcase < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL
      CREATE TABLE notes (
        id INTEGER PRIMARY KEY,
        title TEXT NOT NULL,
        body TEXT NOT NULL DEFAULT '',
        pinned INTEGER NOT NULL DEFAULT 0 CHECK (pinned IN (0, 1))
      ) STRICT
    SQL
    execute <<~SQL
      CREATE VIRTUAL TABLE notes_search
      USING fts5(title, body, content='notes', content_rowid='id', tokenize='porter unicode61')
    SQL
    execute <<~SQL
      CREATE TRIGGER notes_search_insert AFTER INSERT ON notes BEGIN
        INSERT INTO notes_search (rowid, title, body) VALUES (new.id, new.title, new.body);
      END
    SQL
    execute <<~SQL
      CREATE TRIGGER notes_search_update AFTER UPDATE OF title, body ON notes BEGIN
        INSERT INTO notes_search (notes_search, rowid, title, body) VALUES ('delete', old.id, old.title, old.body);
        INSERT INTO notes_search (rowid, title, body) VALUES (new.id, new.title, new.body);
      END
    SQL
    execute <<~SQL
      CREATE TRIGGER notes_search_delete AFTER DELETE ON notes BEGIN
        INSERT INTO notes_search (notes_search, rowid, title, body) VALUES ('delete', old.id, old.title, old.body);
      END
    SQL
  end

  def down
    drop_table :notes_search
    drop_table :notes
  end
end
