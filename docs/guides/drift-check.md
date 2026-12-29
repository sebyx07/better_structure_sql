# Drift check in CI

A migration is merged without its dump. A merge keeps one half of a change. Somebody adds an index in a console. In each case the committed dump and the database no longer say the same. `rails db:schema:verify` finds out: it dumps the database, compares the result with the committed file or directory, and writes to neither.

```
$ rails db:schema:verify
--- db/structure.sql
+++ the database

Schema changes: 1 added, 1 changed

added index index_posts_on_status on posts
+CREATE INDEX index_posts_on_status ON public.posts USING btree (status);

changed table users
@@ -3,5 +3,6 @@
   "email" varchar NOT NULL,
   "created_at" timestamp(6) NOT NULL,
   "updated_at" timestamp(6) NOT NULL,
+  "nickname" varchar,
   PRIMARY KEY ("id")
 );

db/structure.sql does not match the database.
  The database is right: rails db:schema:dump_better, then commit db/structure.sql
  db/structure.sql is right: the database is behind, run its migrations (rails db:migrate)
```

| Exit status | Means |
|---|---|
| 0 | Same schema |
| 1 | Drift, listed object by object |
| 2 | Could not compare: no dump on disk, a file that cannot be read, a Ruby schema, an invalid configuration, a database that does not answer, or an account without a privilege it needs. The reason is on standard error |

Objects are matched by name, so their position in the file does not matter, and neither do the line breaks of Windows. Two orders count: that of MySQL and SQLite triggers on the same table, timing and event, because it is their firing order, and on MySQL and MariaDB which unique key stands in for the primary key of a table that has none. [Your own files](../features/multi-file-output.md#your-own-files) in a schema directory are not compared. It checks the primary database; in an application with several, each has a task of its own, `db:schema:verify:<name>`.

## GitHub Actions

```yaml
# .github/workflows/schema.yml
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
        image: postgres           # add the major version you run in production
        env:
          POSTGRES_PASSWORD: postgres
        ports: ["5432:5432"]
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
      - name: The dump loads, has every migration, and is what a dump writes
        run: bin/rails db:create db:schema:load db:abort_if_pending_migrations db:schema:verify
      - name: The migrations produce the committed dump
        run: |
          bin/rails db:drop
          rm -r db/structure.sql      # or db/schema
          bin/rails db:create db:migrate
          git restore db/
          git clean -fd db/
          bin/rails db:schema:verify
```

Take the default image of PostgreSQL for tests, not the Alpine one: loading a schema takes about 2.5 to 3 times as long there. A real application's schema with 320 tables took 5.9 seconds instead of 2.1.

The two steps find different mistakes. An empty cell means that the step can pass all the same:

| Mistake | First step | Second step |
|---|---|---|
| The dump does not load | Found | |
| A migration was committed without its dump | Found | Found |
| The dump was edited by hand, and is not what the gem writes | Found | Found |
| The dump was edited by hand, in the format of the gem | | Found |
| A merge kept a migration's version but lost its change, put it into another table, or brought a dropped table back | | Found |
| A migration was edited after it was dumped | | Found |

- `rm` is there because Rails 8 loads a dump into an empty database instead of running the migrations. (`db:migrate:reset` does without it, but leaves an empty database on SQLite.)
- `git restore db/` brings the committed dump back, which `db:migrate` has written anew. Without it the check compares a file with itself.
- `git clean -fd db/` deletes the files that a schema directory got in addition. When a merge lost the file of a table, `db:migrate` writes it again, and the check would find nothing missing.
- Leave the second step out when old migrations no longer run from scratch, or were deleted. Then nothing in CI finds a merge that put a column into the wrong table or brought a dropped table back. Before such a pull request goes in, merge main into it locally and run `rails db:migrate`, also when git reports no conflict: it fails, or writes the right dump.
- Columns are compared in order. A development database that ran two branches' migrations in another order than their versions gives another dump than one made from scratch. Commit the one made from scratch.

In an application with a `config/ci.rb`, the first step fits there too:

```ruby
CI.run do
  step 'Schema: drift', 'env RAILS_ENV=test bin/rails db:drop db:create db:schema:load db:abort_if_pending_migrations db:schema:verify'
end
```

## Production

The same task answers whether a deployed database still matches the release that runs on it:

```bash
RAILS_ENV=production rails db:schema:verify
```

It only reads. Run it after `db:migrate` in a deploy, or on a schedule, to find an index or a column someone created by hand.

In a scheduled run, exit 2 is not drift: usually the database did not answer, or the account lacks a privilege. The reason is on standard error. Exit 1 is drift, unless the application itself does not start: then Rake ends with 1 before the task runs. Only a run that found drift prints `does not match the database`.

## Read the result in Ruby

```ruby
committed = BetterStructureSql::SchemaDiff.read('db/structure.sql')
database = BetterStructureSql::SchemaDiff.dump
diff = BetterStructureSql::SchemaDiff.new(committed, database, dialect: :postgresql)

diff.empty?                                                 # false when they differ
diff.changes.map { |change| [change.action, change.object_type, change.name] }
```

## Labels on a change

A change that is known to cost something says so under its title. The summary counts the changed objects with each label:

```
Schema changes: 1 changed (1 destructive)

changed table users
! destructive: changes column "nickname" from varchar(100) to varchar(50)
! destructive: drops column "balance"
```

| Label | Given to |
|---|---|
| `destructive` | A dropped table, sequence or column, except a generated column; `NOT NULL` added to an existing column; a column type known to hold less than the old one (a smaller integer, a shorter string, fewer digits, `timestamp` to `date`, ...), or changed between `uuid` and a number or date; a column that becomes a generated one; an enum value removed |
| `security` | A row level security policy changed or dropped, or a new permissive one; row level security switched off or no longer forced |

- The labels do not change the exit status.
- No label means that nothing is known, not that the change is safe. A change to another kind of type, such as `text` to `integer`, has none, and no change of a column type on SQLite has. Dropped indexes, constraints, views and functions have none: the schema alone recreates them.
- A dump cannot tell a rename from a drop, so a renamed table or column is labelled too.
- The direction is from old to new. For `db:schema:verify` that is from the committed dump to the database.

In Ruby: `change.risks` and `change.destructive?`.

`rails db:schema:diff` compares two [stored versions](../schema_versions.md#comparing-versions), or one of them with the database, with the same output and exit statuses.
