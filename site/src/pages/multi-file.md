---
title: Multi-file layouts
description: Split a large dump into a directory that diffs, reviews and merges well.
---

Give `output_path` a path without an extension and the dump becomes a directory:

```ruby config/initializers/better_structure_sql.rb
BetterStructureSql.configure do |config|
  config.output_path = 'db/schema'
  config.file_layout = :per_object # or :chunked, the default
end
```

Then dump, remove the old file and commit the directory:

```bash
bin/rails db:schema:dump
git rm db/structure.sql
git add db/schema config/initializers/better_structure_sql.rb
```

Loading works the same as with one file. `db:schema:load`, `db:test:prepare` and `maintain_test_schema!` all accept the directory.

## Which layout

| | `:chunked` | `:per_object` |
|---|---|---|
| Files | `000001.sql`, `000002.sql`, up to about 500 lines each | `users.sql`, `orders.sql` |
| A new table | Can move later tables into the next file | Adds files, moves none |
| Two branches add a table each | Conflicts in several files | A conflict in the version list only |
| History of one table | Mixed with its neighbours | `git log db/schema/05_tables/users.sql` |
| Number of files | Few | About one per table for each kind of object it has |

Choose `:per_object` when several people change the schema in parallel. Choose `:chunked` when you only want to avoid one very long file.

## Directories

The number is the load order. A directory exists only when it has content.

| Path | Holds |
|---|---|
| `_header.sql` | Session settings |
| `_manifest.json` | A summary for tools. The loader does not read it |
| `01_extensions/` | Extensions. On SQLite, settings stored in the file |
| `02_types/` | Collations, text search, enum, composite and range types, domains |
| `03_functions/` | Functions that need no table or view, and types that need such a function |
| `04_sequences/` | Sequences |
| `05_tables/` | Tables, each with its partitions. Also a function, type or view that a table needs first |
| `06_indexes/` | Indexes, extended statistics, table settings. Also a function that an index needs first |
| `07_foreign_keys/` | Foreign keys. On SQLite they are part of the table |
| `08_views/` | Views, materialized views, and functions and types that need a table or view |
| `09_triggers/` | Triggers and rules |
| `10_comments/` | Comments |
| `11_policies/` | Row level security |
| `12_events/` | MySQL events |
| `20_migrations/` | The `schema_migrations` versions |

A dump deletes the files it wrote earlier and no longer needs, and leaves other files alone. The loader runs every `.sql` file in a numbered directory. Put SQL of your own that should be loaded into one the gem does not use, such as `30_custom/`, and any other file elsewhere.

## One file per object

```text db/schema
05_tables/
  orders.sql
  users.sql
06_indexes/
  orders.sql              every index of orders
  users.sql
08_views/
  active_users.sql
  ~1-active_admins.sql    reads active_users, so it loads after it
20_migrations/
  000001.sql              the version list, split by lines in both layouts
```

- Everything that belongs to a table and lives in the same directory shares that table's file.
- `~1-`, `~2-` and so on say how many steps of other objects come first. `~` sorts after letters and digits, which makes name order the load order.
- A name that is not a safe file name everywhere, such as `Order Items`, becomes a readable part and a short digest.

## Chunked files

Statements are added to a file until it has `max_lines_per_file` lines. One that would cross the limit still fits while the file stays under `max_lines_per_file` times `overflow_threshold`. A statement is never split, so one that is longer than the limit has a file to itself. The same schema always gives the same split.

## Merging branches

Two branches that each add a migration both change the end of the version list, and git reports a conflict although nothing disagrees. The gem comes with a merge driver that merges the dump object by object. Two different changes to the same object or column are still a conflict, and so is everything that may not fit together, such as an index on a column that the other branch dropped.

Tell git which files it is for, and commit that:

```text .gitattributes
db/structure.sql merge=schema
```

Then register it once in every clone, for example in `bin/setup`:

```bash
git config merge.schema.name "schema dump, object by object"
git config merge.schema.driver 'bundle exec better_structure_sql merge-driver %O %A %B %P || { test $? -eq 100 && exit 1; exit 129; }'
```

It runs during a merge, a rebase or a cherry-pick, and needs no database. The end of the line makes git stop when the driver cannot run, for example because a gem is not installed. A clone that has not registered it falls back to git's own merge.

Git merges the files of a directory one by one, so only a single file shows the driver the whole schema. In a directory, a column that one branch drops and an index that the other one adds to it are in two files, and there is no conflict. With `:chunked`, a table that gets new columns can also push another one into the next file: if the other branch drops that other one, it can be back after the merge. So use the driver for a directory only when CI has both steps of [this job](/ci/): the first loads the schema into an empty database, the second compares it with a migrated one. And prefer `:per_object`:

```text .gitattributes
db/schema/**/*.sql merge=schema
db/schema/_manifest.json merge=schema
```

> [!NOTE]
> GitHub does not run merge drivers, so a pull request can still show a conflict. Merge or rebase the branch on your machine and push the result.

Your database still has the state of one branch. Migrate, and compare:

```bash
bin/rails db:migrate
git status --short db/
```

No output means that the merge was right. Otherwise commit what it lists: the dump of a migrated database is correct. This is also the way out of any conflict in a dump. Take either side, migrate, dump.
