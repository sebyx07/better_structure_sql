CREATE TABLE articles (id INTEGER PRIMARY KEY, title TEXT, body TEXT);

-- Named before the table it indexes, and kept current by triggers
CREATE VIRTUAL TABLE "article_index" USING fts5 (title, body, content='articles', content_rowid='id', tokenize='porter unicode61');
CREATE TRIGGER articles_ai AFTER INSERT ON articles BEGIN
  INSERT INTO article_index (rowid, title, body) VALUES (new.id, new.title, new.body);
END;
CREATE TRIGGER articles_ad AFTER DELETE ON articles BEGIN
  INSERT INTO article_index (article_index, rowid, title, body) VALUES ('delete', old.id, old.title, old.body);
END;

CREATE VIRTUAL TABLE IF NOT EXISTS plain_fts USING fts5(subject, content UNINDEXED, prefix='2 3');
CREATE VIRTUAL TABLE [contentless; (fts)] USING fts5(x, content='');
CREATE VIRTUAL TABLE a_vocabulary USING fts5vocab('plain_fts', 'row');

-- Named like a table that notes_index has of its own, but it holds what is indexed
CREATE TABLE notes_index_content (id INTEGER PRIMARY KEY, body TEXT);
CREATE INDEX notes_index_content_body ON notes_index_content (body);
CREATE VIRTUAL TABLE notes_index USING fts5(body, content = "Notes_Index_Content", content_rowid='id');

-- Named like a table of plain_fts, but an ordinary one
CREATE TABLE plain_fts_notes (id INTEGER PRIMARY KEY);
CREATE INDEX plain_fts_notes_id ON plain_fts_notes (id);

INSERT INTO plain_fts (subject) VALUES ('rows of a virtual table are data');
