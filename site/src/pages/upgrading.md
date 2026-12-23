---
title: Upgrading
description: What to expect in your dump and your settings when you update the gem.
---

## Every upgrade

```bash
bundle update better_structure_sql
bin/rails db:schema:dump_better
bin/rails db:schema:doctor
```

`bundle add` wrote the version into your Gemfile, for example `"~> 0.3.1"`. Change it first, otherwise `bundle update` stays below the next minor release.

If the dump changed, commit it on its own, so that nobody has to look for a schema change in it. A dump that an earlier release wrote, and that loaded there, still loads.

This page covers what most apps meet. The [full upgrade guide](https://github.com/sebyx07/better_structure_sql/blob/main/docs/upgrading.md) has every breaking change and the steps from 0.2, and the [changelog](https://github.com/sebyx07/better_structure_sql/blob/main/CHANGELOG.md) lists everything.

## From 0.3: the dump

A single-file dump now ends with a line break, so expect at least that one line in the diff. In a directory it is `_header.sql` and `_manifest.json`. A schema of ordinary tables, indexes and foreign keys changes in nothing else.

Objects that were missing before now appear:

- **PostgreSQL:** row level security, rewrite rules, collations, text search, extended statistics, aggregates, and comments on more kinds of objects
- **MySQL and MariaDB:** partitions, scheduled events, and column comments as part of the table
- **SQLite:** virtual tables. The internal tables behind them are gone from the dump, because it did not load with them

Switch a type off with its `include_*` option if you do not want it: [Configuration](/configuration/#object-types).

> [!WARNING]
> Earlier releases did not dump row level security. A database that was created from such a dump filters no rows, and nothing told you. If you use policies, commit a new dump, then run `bin/rails db:schema:verify` against every database that was loaded from an old one.

## From 0.3: settings

- `schemas` accepts only `['public']`. Other values used to be ignored, so their objects were missing without a word. Remove the line.
- On and off options accept only `true` and `false`. The string `'false'`, for example from an environment variable, used to switch an option on.
- `include_rules` is now `true` by default, and does something.
- The `postgresql` settings object is gone. It never had an effect.

A wrong value stops the dump with a message that names the option.

## From 0.3: tasks

- `db:schema:load` refuses a database that already has tables of the schema. It used to skip them and record their migrations as run. Load into an empty database, or run `db:migrate`.
- `better_structure_sql:install` writes only the initializer, with both `replace_default_*` options on. Add `--schema-versions` for the table. Your existing initializer stays as it is.

## From 0.3: schema versions on MySQL

The table for schema versions was created with columns that hold 64 KB, too small for many schemas. New installations get larger ones. In an existing app, widen them with a migration:

```ruby db/migrate/..._widen_schema_versions.rb
def change
  change_column :better_structure_sql_schema_versions, :content, :text, limit: 16.megabytes, null: false
  change_column :better_structure_sql_schema_versions, :zip_archive, :binary, limit: 16.megabytes
end
```

PostgreSQL and SQLite are not affected.
