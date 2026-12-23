---
title: Getting started
description: Install the gem, let Rails write its schema dump with it, and commit the result.
---

## Install

```bash
bundle add better_structure_sql
bin/rails generate better_structure_sql:install
bin/rails db:migrate
```

The generator writes `config/initializers/better_structure_sql.rb` with two settings switched on:

```ruby config/initializers/better_structure_sql.rb
BetterStructureSql.configure do |config|
  config.replace_default_dump = true
  config.replace_default_load = true

  config.output_path = 'db/structure.sql'
end
```

From then on Rails' own tasks use the gem. There is no new command to learn:

| Task | What it does now |
|---|---|
| `db:migrate`, `db:schema:dump` | Write `db/structure.sql` |
| `db:schema:load`, `db:setup`, `db:prepare`, `db:test:prepare` | Load it |

`db:migrate` writes the dump even when no migration is pending, so the third command above already gave you one.

## Prove that it loads

```bash
bin/rails db:test:prepare
bin/rails db:schema:doctor
```

The first command builds the test database from the dump. The second lists anything your database has that the dump leaves out, such as a table outside the `public` schema. Then commit the dump and the setup:

```bash
git add db/structure.sql config/initializers/better_structure_sql.rb Gemfile Gemfile.lock
```

## Databases

The database is detected from the connection. `pg` comes with the gem. MySQL, MariaDB and SQLite need the driver your app already uses in its Gemfile.

| Connection adapter | Database | Driver gem |
|---|---|---|
| `postgresql`, `postgis` | PostgreSQL | `pg` |
| `mysql2`, `trilogy` | MySQL, MariaDB | `mysql2` or `trilogy` |
| `sqlite3` | SQLite | `sqlite3` |

The minimum Ruby and Rails versions are in the [gemspec](https://github.com/sebyx07/better_structure_sql/blob/main/better_structure_sql.gemspec). The database versions tested are in the [CI workflow](https://github.com/sebyx07/better_structure_sql/blob/main/.github/workflows/ci.yml).

## Coming from schema.rb

`schema.rb` has no way to write a function, a trigger, a view or a policy. Moving to SQL keeps them.

1. Migrate your development database fully, then install as above. The first dump is made from that database.
2. Run `bin/rails db:test:prepare` and your test suite.
3. Remove the old file with `git rm db/schema.rb` and commit the dump.
4. Update whatever names `db/schema.rb`: CI cache keys, deploy scripts, onboarding notes.

To go back, set both `replace_default_*` options to `false`, remove any `schema_format = :sql` from `config/application.rb`, run `bin/rails db:schema:dump` and commit `db/schema.rb`.

## Coming from Rails' structure.sql

Nothing else changes, but the first dump rewrites the whole file in the format shown on the [home page](/). Put that commit in a pull request of its own.

## Try it without touching Rails' tasks

Leave both `replace_default_*` options off and write to another path:

```ruby config/initializers/better_structure_sql.rb
BetterStructureSql.configure do |config|
  config.output_path = 'db/better_structure.sql'
end
```

```bash
bin/rails db:schema:dump_better
```

Only `db:schema:dump_better` and `db:schema:load_better` use the gem then. Compare the two files and decide.

## Where to go next

- [Multi-file layouts](/multi-file/), when one file is too long to review or conflicts on every merge
- [Drift check in CI](/ci/), so a forgotten dump fails the build
- [Configuration](/configuration/), for every option and its default
