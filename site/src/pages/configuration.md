---
title: Configuration
description: Every option, its default and what it changes.
---

Options are set in an initializer. Each one has a default, so you only write the lines that differ.

```ruby config/initializers/better_structure_sql.rb
BetterStructureSql.configure do |config|
  config.output_path = 'db/schema'
  config.replace_default_dump = true
  config.replace_default_load = true
end
```

All options are checked before a dump. A wrong value raises `BetterStructureSql::ConfigurationError`, which names the option, what it accepts and what it got.

## Output

| Option | Default | Effect |
|---|---|---|
| `output_path` | `'db/structure.sql'` | Where the dump goes, relative to `Rails.root`. A path without an extension is a [directory](/multi-file/). |
| `replace_default_dump` | `false` | `db:schema:dump`, and the dump after `db:migrate`, use the gem. Also sets `schema_format = :sql`. |
| `replace_default_load` | `false` | `db:schema:load`, `db:setup` and `db:test:prepare` load through the gem. MySQL and MariaDB [need it](/databases/mysql/#loading-a-dump) for a single file. |
| `adapter` | `:auto` | `:auto` reads it from the connection. `:postgresql`, `:mysql` or `:sqlite` force one for the primary database, for a connection adapter the gem does not know by name. |

The generated initializer sets both `replace_default_*` options to `true`. They have no effect when `output_path` ends in `.rb`.

## Directory output

These apply when `output_path` is a directory. See [Multi-file layouts](/multi-file/).

| Option | Default | Effect |
|---|---|---|
| `file_layout` | `:chunked` | `:chunked` fills files up to a line limit. `:per_object` writes one file per table, view or function. |
| `max_lines_per_file` | `500` | Line limit of a chunked file, and of the `schema_migrations` files in both layouts. |
| `overflow_threshold` | `1.1` | A file may grow to `max_lines_per_file` times this before the next one starts. At least `1.0`. |
| `generate_manifest` | `true` | Write `_manifest.json`. `false` also removes one left by an earlier dump. |

## Object types

Everything a database supports is dumped. Set an option to `false` to leave a type out. An option for a type your database does not have changes nothing.

| Option | Default | Covers | Databases |
|---|---|---|---|
| `include_extensions` | `true` | Extensions. On SQLite, the settings stored in the file | PostgreSQL, SQLite |
| `include_custom_types` | `true` | Enum, composite and range types, collations, text search | PostgreSQL |
| `include_domains` | `true` | Domains | PostgreSQL |
| `include_sequences` | `true` | Sequences | PostgreSQL, MariaDB |
| `include_functions` | `true` | Functions, procedures, aggregates | PostgreSQL, MySQL, MariaDB |
| `include_views` | `true` | Views, with their triggers and rules | All |
| `include_materialized_views` | `true` | Materialized views and their indexes | PostgreSQL |
| `include_triggers` | `true` | Triggers | All |
| `include_rules` | `true` | Rewrite rules | PostgreSQL |
| `include_policies` | `true` | Row level security and its policies | PostgreSQL |
| `include_events` | `true` | Scheduled events | MySQL, MariaDB |
| `include_comments` | `true` | Comments. On MySQL and MariaDB, routines and events keep theirs | PostgreSQL, MySQL, MariaDB |

Tables, indexes, extended statistics, foreign keys and the `schema_migrations` rows are always part of a dump.

> [!WARNING]
> Leaving a type out can give you a dump that does not load, when a table needs what is missing. `bin/rails db:schema:doctor` names what each switched-off option leaves out.

## Formatting

| Option | Default | Effect |
|---|---|---|
| `search_path` | `'"$user", public'` | PostgreSQL: written to the dump as `SET search_path TO ...`. |
| `sort_tables` | `true` | Tables by name. `false` keeps the order the adapter reads them in. |
| `indent_size` | `2` | Spaces per indent level. |
| `add_section_spacing` | `true` | A blank line between the sections of a single file. |
| `schemas` | `['public']` | The only accepted value. A dump contains the PostgreSQL schema `public` and no other. |

## Schema versions

| Option | Default | Effect |
|---|---|---|
| `enable_schema_versions` | `false` | Needed by `db:schema:store`, `db:schema:versions` and `db:schema:cleanup`. |
| `schema_versions_limit` | `10` | How many versions to keep after storing one. `0` keeps all. |

See [Schema versions](/schema-versions/). Who may open the web UI is set on `BetterStructureSql::Engine`: see [Web UI](/web-ui/#who-may-see-it).

## Several databases

`output_path` belongs to the primary database. Every other database keeps the path Rails gives it (`db/<name>_structure.sql`), and the gem dumps and loads it there.

A database that has only a Ruby schema file, such as `db/queue_schema.rb` from Solid Queue, keeps that file. Set `schema_format: sql` for it in `config/database.yml` to switch it. `SCHEMA=` and `SCHEMA_FORMAT=` override the path and the format, as in Rails.
