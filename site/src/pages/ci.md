---
title: Drift check in CI
nav: Drift check in CI
description: Fail the build when the committed dump and the migrations disagree.
---

A migration is merged without its dump. A merge keeps one half of a change. Somebody adds an index in a console. In each case `db/structure.sql` and the database no longer say the same, and nobody notices until a test database is missing a column.

`db:schema:verify` dumps the database, compares the result with the committed file or directory, and writes to neither.

```diff bin/rails db:schema:verify
--- db/structure.sql
+++ the database

Schema changes: 1 added, 2 changed (1 destructive)

added index index_invoices_on_paid_at on invoices
+CREATE INDEX index_invoices_on_paid_at ON public.invoices USING btree (paid_at);

changed table accounts
! destructive: drops column "updated_at"
@@ -2,6 +2,5 @@
   "id" bigint NOT NULL DEFAULT nextval('accounts_id_seq'::regclass),
   "email" varchar NOT NULL,
   "created_at" timestamp(6) NOT NULL,
-  "updated_at" timestamp(6) NOT NULL,
   PRIMARY KEY ("id")
 );

changed table invoices
@@ -5,5 +5,6 @@
   "total" numeric(12,2),
   "created_at" timestamp(6) NOT NULL,
   "updated_at" timestamp(6) NOT NULL,
+  "paid_at" timestamptz,
   PRIMARY KEY ("id")
 );

db/structure.sql does not match the database.
  The database is right: rails db:schema:dump_better, then commit db/structure.sql
  db/structure.sql is right: the database is behind, run its migrations (rails db:migrate)
```

Objects are matched by name, so their place in the file does not matter. The one exception is several triggers on one table in MySQL and SQLite: they fire in that order. Changes that can lose data or open access to rows are marked.

| Exit status | Meaning |
|---|---|
| 0 | The same schema |
| 1 | A difference, listed object by object |
| 2 | Could not compare: no dump, a Ruby schema, a wrong setting, or a database that does not answer. The reason is on standard error |

## GitHub Actions

```yaml .github/workflows/schema.yml
name: Schema
on:
  pull_request:
  push:
    branches: [main]

permissions:
  contents: read

jobs:
  verify:
    runs-on: ubuntu-latest
    services:
      postgres:
        image: postgres # add the major version you run in production
        env:
          POSTGRES_PASSWORD: postgres
        ports: ['5432:5432']
        options: >-
          --health-cmd "pg_isready -U postgres"
          --health-interval 5s
          --health-timeout 5s
          --health-retries 10
    env:
      RAILS_ENV: test
      DATABASE_URL: postgresql://postgres:postgres@localhost:5432/app_test
    steps:
      - uses: actions/checkout@v7
      - uses: ruby/setup-ruby@v1
        with:
          bundler-cache: true
      - name: The dump loads and has every migration
        run: bin/rails db:create db:schema:load db:abort_if_pending_migrations db:schema:verify
      - name: The migrations produce the committed dump
        run: |
          bin/rails db:migrate:reset
          git restore db/
          git clean -fd db/
          bin/rails db:schema:verify
```

`db:migrate:reset` writes a new dump over the committed one. `git restore db/` brings the committed one back, otherwise the check would compare a file with itself. `git clean -fd db/` deletes the files that the reset added to a schema directory: when a merge lost the file of a table, it is one of them, and the check would find nothing missing.

The two steps find different mistakes. An empty cell means that the step can pass all the same:

| Mistake | First step | Second step |
|---|---|---|
| The dump does not load | Found | |
| A migration was committed without its dump | Found | Found |
| The dump was edited by hand, and is not what the gem writes | Found | Found |
| The dump was edited by hand, in the format of the gem | | Found |
| A merge kept a migration's version but lost its change | | Found |
| A migration was edited after it was dumped | | Found |

Leave the second step out if your old migrations no longer run from scratch.

> [!NOTE]
> Columns are compared in order. If your development database ran two branches' migrations in another order than CI does, the dump differs. Run `bin/rails db:migrate:reset` and commit that dump.

## In production

The same task tells you whether a deployed database still matches the release that runs on it. It only reads:

```bash
RAILS_ENV=production bin/rails db:schema:verify
```

Run it after `db:migrate` in a deploy, or on a schedule, to find an index or a column that somebody created by hand.

## Several databases

`db:schema:verify` checks the primary database. Each of the others has its own task, for example `db:schema:verify:animals`.

## From Ruby

```ruby
committed = BetterStructureSql::SchemaDiff.read('db/structure.sql')
database = BetterStructureSql::SchemaDiff.dump
diff = BetterStructureSql::SchemaDiff.new(committed, database, dialect: :postgresql)

diff.empty?
diff.changes.map { |change| [change.action, change.object_type, change.name] }
```
