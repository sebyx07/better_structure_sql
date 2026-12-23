---
title: Tasks
description: What each rake task does, what it needs and how it exits.
---

## Dump and load

| Task | What it does |
|---|---|
| `db:schema:dump_better` | Writes the dump to `output_path`. |
| `db:schema:load_better` | Loads the file or directory at `output_path`. Drops nothing, and refuses a database that has tables of the schema already. |
| `db:schema:dump`, `db:schema:load` | Rails' own tasks. They use the gem when `replace_default_dump` and `replace_default_load` are on. |

With several databases in `config/database.yml` there is one task per database as well, such as `db:schema:dump_better:animals`.

Loading refuses a protected environment such as production, like Rails' own `db:schema:load`. If a statement fails, the error names the file, the line and the statement.

## Check

| Task | What it does | Exit status |
|---|---|---|
| `db:schema:verify` | Compares the committed dump with the database and changes neither. See [Drift check in CI](/ci/). | 0 same, 1 different, 2 could not compare |
| `db:schema:doctor` | Lists what a dump leaves out, and settings that do not do what they say. | 0, or 1 when a dump or a load would fail. With `STRICT=1` also for warnings |

### The doctor

It connects to your database and reports, most severe first:

- objects a dump does not contain, such as a table in another schema or a foreign data wrapper
- objects that need each other, so that no order of statements loads
- what a switched-off `include_*` option leaves out
- a dump that git ignores, or files left over from another layout
- on MySQL, object types that the account is not allowed to see

Every finding comes with what to do about it:

```text bin/rails db:schema:doctor
Warnings (1)
  * Not in the dump: schema reporting (only schema public is dumped; it has 1 table)
    To do: Create it in a step of its own when a database is set up from the dump

Left out on purpose (1)
  * Not in the dump: grants on 1 relation (roles belong to the server)
    To do: Set it up in every environment that needs it
```

## Schema versions

`store`, `versions` and `cleanup` need `enable_schema_versions`: without it they say so, do nothing and exit with 0. All of them need the table. See [Schema versions](/schema-versions/).

| Task | What it does |
|---|---|
| `db:schema:store` | Stores the dump on disk as a version. Does nothing when the latest version is the same. |
| `db:schema:versions` | Lists the stored versions. `FORMAT=json` prints JSON. |
| `db:schema:cleanup` | Deletes versions beyond `schema_versions_limit`. |
| `db:schema:diff[3,5]` | Compares two versions object by object. Without arguments, the two latest SQL ones; `current` is the database. Exits like `db:schema:verify`. |
| `db:schema:history[users]` | Lists the versions in which an object changed. |
| `db:schema:restore[5]` | Replaces the database with a version. **Drops all data**, so it needs `CONFIRM=1` and refuses protected environments. |

In zsh, quote a task that has brackets: `bin/rails "db:schema:diff[3,5]"`.

## Map of the schema

`db:schema:map` prints a short Markdown document: one line per table with its columns, keys and relations, then a Mermaid diagram. It is meant for reading, by a person new to the project or by a coding agent that would otherwise read the whole dump.

```bash
bin/rails db:schema:map
bin/rails db:schema:map OUT=docs/schema.md
bin/rails db:schema:map TABLES=invoices
```

`OUT` writes a file. `TABLES` limits the map to those tables and the ones they connect to. For the two tables on the [home page](/) it prints:

````text bin/rails db:schema:map
# Schema map

`*` primary key, `!` not null, `=` unique, `->` foreign key, `~>` named like a foreign key but not one

## Tables (2)

- **accounts**: id* bigint, email!= varchar, timestamps
- **invoices**: id* bigint, account_id! -> accounts, status! varchar, total numeric(12,2), timestamps

## Relations

```mermaid
erDiagram
  "accounts" ||--o{ "invoices" : "account_id"
```
````

Note `~>`: a column named `account_id` without a foreign key shows up here, which makes missing keys easy to spot.

## Events

Each dump, load and store publishes an `ActiveSupport::Notifications` event: `dump.better_structure_sql`, `load.better_structure_sql` and `store.better_structure_sql`.

```ruby
ActiveSupport::Notifications.subscribe('dump.better_structure_sql') do |event|
  Rails.logger.info("Schema dump: #{event.duration.round} ms, #{event.payload[:objects]}")
end
```
