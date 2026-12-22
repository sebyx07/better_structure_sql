PRAGMA user_version = 7;
PRAGMA application_id = 1112755525;

CREATE TABLE "schema_migrations" ("version" varchar NOT NULL PRIMARY KEY);
INSERT INTO "schema_migrations" (version) VALUES ('20250101000001'), ('20240101000001');
CREATE TABLE "ar_internal_metadata" ("key" varchar NOT NULL PRIMARY KEY, "value" varchar, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);

CREATE TABLE IF NOT EXISTS "users" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "email" varchar(255) DEFAULT '' NOT NULL, "balance" decimal(10,2) DEFAULT 0.0, "active" boolean DEFAULT 1);

CREATE TABLE regions (code TEXT NOT NULL, country TEXT NOT NULL, name TEXT COLLATE NOCASE, PRIMARY KEY (country, code)) WITHOUT ROWID;
CREATE TABLE settings (key TEXT PRIMARY KEY, value ANY, version INTEGER NOT NULL) STRICT, WITHOUT ROWID;

-- Every way to quote an identifier, and names that need it
CREATE TABLE [square name] ([a b] INTEGER, `c``d` TEXT, "e""f" TEXT, 'g h' TEXT, "select" TEXT);
CREATE TABLE `back (tick)` (`id` INTEGER PRIMARY KEY, [total (net)] INTEGER AS (`id` * 2));
CREATE TABLE "größe 📏" ("länge" REAL, "öffnung" TEXT DEFAULT 'ü;ß');
CREATE TABLE sqliteXfoo (a INTEGER);
CREATE TABLE "case" ("end" INTEGER, "begin" INTEGER);

-- Quotes, commas, parentheses and semicolons where they are not syntax
CREATE TABLE ledger ( -- it's the "ledger" (all, of it; really
  id INTEGER PRIMARY KEY, -- identifier
  amount INTEGER NOT NULL DEFAULT 0 CHECK (amount > -1000000), /* don't ) ; -- */
  -- gross
  /* the total, (see "amount" */ total INTEGER GENERATED ALWAYS AS (amount * /* ) */ (1 + 1)) STORED,
  label TEXT AS (upper(note) || ');') VIRTUAL,
  note TEXT DEFAULT 'it''s, (here); -- not a comment


and /* neither */ is this  
-- note
end',
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "chk ledger" CHECK (amount BETWEEN 0 AND (10 * 100) AND note <> ')'),
  CONSTRAINT [chk2] CHECK (note <> 'CONSTRAINT x CHECK (')
);

-- Text ALTER TABLE leaves behind
CREATE TABLE before_rename (id INTEGER PRIMARY KEY, first TEXT /* 1st, ( */, second TEXT, third TEXT, UNIQUE (first, second));
CREATE INDEX before_rename_second ON before_rename (second) WHERE first IS NOT NULL;
ALTER TABLE before_rename RENAME TO [after rename];
ALTER TABLE "after rename" ADD COLUMN "fourth" varchar DEFAULT 'a, (b' NOT NULL;
ALTER TABLE "after rename" ADD COLUMN fifth INTEGER AS (id + 1) VIRTUAL;
ALTER TABLE "after rename" RENAME COLUMN first TO `1st one`;
ALTER TABLE "after rename" DROP COLUMN third;

CREATE TABLE copied AS SELECT id, email AS "e mail", balance FROM users;
