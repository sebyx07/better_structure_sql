CREATE TABLE people (id INTEGER PRIMARY KEY, email TEXT UNIQUE, name TEXT, score INTEGER, deleted_at TEXT, UNIQUE (name, score));

CREATE INDEX z_people_score ON people (score DESC, name COLLATE NOCASE);
CREATE UNIQUE INDEX a_people_lower_email ON people (lower(email)) WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS "people by; ""name""" ON people (name || ' -- ' || email, score) WHERE name <> 'x;y';
CREATE INDEX [people comment] ON people ( -- the score, (again
  score /* ; */
);
CREATE INDEX people_commented ON people (name) /* covers the report */;
CREATE INDEX people_owned ON people (name) /*owner:billing*/;
