CREATE TABLE posts (id INTEGER PRIMARY KEY, title TEXT, status TEXT, touched INTEGER DEFAULT 0);
CREATE TABLE audit (id INTEGER PRIMARY KEY, entry TEXT);

-- A view reads views that follow it in name order
CREATE VIEW c_published AS SELECT id, title FROM posts WHERE status = 'published';
CREATE VIEW b_titles (post_id, "post title") AS SELECT id, title FROM c_published;
CREATE VIEW a_count /* AS (nothing */ AS -- counts; really
  WITH titles AS (SELECT * FROM b_titles)
  SELECT count(*) AS total, 'a


b' AS gap FROM titles;
CREATE VIEW [d editable] AS SELECT id, title FROM posts;

CREATE TRIGGER "after insert; edit" INSTEAD OF UPDATE OF title ON [d editable] FOR EACH ROW WHEN new.title <> old.title
BEGIN
  UPDATE posts SET title = CASE WHEN new.title = '' THEN 'END;' ELSE new.title END WHERE id = old.id; -- END;
  INSERT INTO audit (entry) VALUES ('edited; ' || new.title);
END;
CREATE TRIGGER d_editable_delete INSTEAD OF DELETE ON "d editable" BEGIN DELETE FROM posts WHERE id = old.id; END;

-- Fired in the reverse of their creation order
CREATE TRIGGER posts_m AFTER INSERT ON posts BEGIN INSERT INTO audit (entry) VALUES ('m'); END;
CREATE TRIGGER posts_z AFTER INSERT ON posts BEGIN INSERT INTO audit (entry) VALUES ('z'); END;
CREATE TRIGGER posts_a AFTER INSERT ON posts BEGIN INSERT INTO audit (entry) VALUES ('a'); END;
CREATE TRIGGER posts_n INSERT ON posts BEGIN INSERT INTO audit (entry) VALUES ('n (before)'); END;
CREATE TRIGGER posts_b BEFORE INSERT ON posts BEGIN INSERT INTO audit (entry) VALUES ('b (before)'); END;
CREATE TRIGGER posts_touch AFTER UPDATE ON posts WHEN new.touched = old.touched BEGIN UPDATE posts SET touched = touched + 1 WHERE id = new.id; END;
