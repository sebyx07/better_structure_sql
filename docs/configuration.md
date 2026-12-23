# Configuration

Set options in `config/initializers/better_structure_sql.rb`. Every option has a default, so an initializer needs only the lines that differ:

```ruby
BetterStructureSql.configure do |config|
  config.output_path = 'db/schema'
  config.replace_default_dump = true
  config.replace_default_load = true
end
```

A dump validates all options first and raises `BetterStructureSql::ConfigurationError`, which names the option, what it accepts and the value it got. Source of truth: [`configuration.rb`](../lib/better_structure_sql/configuration.rb).

## Output

| Option | Default | Effect |
|---|---|---|
| `output_path` | `'db/structure.sql'` | Where the dump is written, relative to `Rails.root`. A path with no file extension, or ending in `/`, is a [directory](features/multi-file-output.md). Accepts a `Pathname`. |
| `replace_default_dump` | `false` | `rails db:schema:dump`, and the dump after `db:migrate`, use this gem. Sets `schema_format = :sql`. |
| `replace_default_load` | `false` | `rails db:schema:load`, `db:setup` and `db:test:prepare` load through this gem. On MySQL and MariaDB those tasks need it to load a single file: Rails' own load goes through the `mysql` client, which [cannot read the dump](features/multi-database.md#loading-a-mysql-dump). |
| `adapter` | `:auto` | `:auto` detects the database from the connection. `:postgresql`, `:mysql` or `:sqlite` force one for the primary database, for a connection adapter the gem does not know by name. |

Both `replace_default_*` options are ignored when `output_path` ends in `.rb`.

### Several databases

`output_path` belongs to the primary database. The others keep the path Rails gives them (`db/<name>_structure.sql`) and are dumped and loaded by this gem at that path. A non-primary database that has only a Ruby schema file (`db/queue_schema.rb` from Solid Queue, for example) keeps it; `schema_format: sql` in `config/database.yml` switches it. `SCHEMA=` and `SCHEMA_FORMAT=` override the path and the format, as in Rails.

## Directory output

Used when `output_path` is a directory. Details: [Multi-file output](features/multi-file-output.md).

| Option | Default | Effect |
|---|---|---|
| `file_layout` | `:chunked` | `:chunked`: files of about `max_lines_per_file` lines. `:per_object`: one file per table, view, function, ... |
| `max_lines_per_file` | `500` | Line limit of a file in the chunked layout, and of the `schema_migrations` files in both. |
| `overflow_threshold` | `1.1` | A file may reach `max_lines_per_file * overflow_threshold` before a new one starts. At least `1.0`. |
| `generate_manifest` | `true` | Write `_manifest.json`. `false` also removes the one an earlier dump left. |

## What to include

All are `true`. An option for an object type the database lacks does nothing. What each database dumps: [Database adapters](features/multi-database.md).

| Option | Covers | Databases |
|---|---|---|
| `include_extensions` | Extensions; on SQLite the persistent PRAGMAs | PostgreSQL, SQLite |
| `include_custom_types` | Enum, composite and range types, collations, text search configurations | PostgreSQL |
| `include_domains` | Domains | PostgreSQL |
| `include_sequences` | Sequences | PostgreSQL, MariaDB |
| `include_functions` | Functions, procedures, aggregates | PostgreSQL, MySQL, MariaDB |
| `include_views` | Views, with their triggers and rules | all |
| `include_materialized_views` | Materialized views and their indexes | PostgreSQL |
| `include_triggers` | Triggers | all |
| `include_rules` | Rewrite rules | PostgreSQL |
| `include_policies` | Row level security and its policies | PostgreSQL |
| `include_events` | Scheduled events | MySQL, MariaDB |
| `include_comments` | Comments. On MySQL and MariaDB those of tables, columns and indexes: routines and events keep theirs | PostgreSQL, MySQL, MariaDB |

Tables, indexes, extended statistics, foreign keys and the `schema_migrations` rows are always dumped.

Switching an option off can leave a dump that does not load, when a table needs what is missing. `rails db:schema:doctor` names what each switched-off option leaves out, not whether something needs it.

## Formatting

| Option | Default | Effect |
|---|---|---|
| `search_path` | `'"$user", public'` | PostgreSQL: written as `SET search_path TO <value>;`. |
| `sort_tables` | `true` | Sort tables by name. `false` keeps the order the adapter returns, which is by name on PostgreSQL too. |
| `indent_size` | `2` | Spaces per indent level. |
| `add_section_spacing` | `true` | Blank line between sections in a single file. |
| `schemas` | `['public']` | The only accepted value: a dump contains the PostgreSQL schema `public` and nothing else. |

## Schema versions

| Option | Default | Effect |
|---|---|---|
| `enable_schema_versions` | `false` | Needed by `db:schema:store`, `db:schema:versions` and `db:schema:cleanup`. |
| `schema_versions_limit` | `10` | Versions kept after a store. `0` keeps all. |

See [Schema versions](schema_versions.md). Access to the web UI is configured on `BetterStructureSql::Engine`: [Web UI](features/web-ui.md#access-control).

## The generated initializer

`rails generate better_structure_sql:install` writes an initializer that turns on `replace_default_dump` and `replace_default_load`. Options that applications often change follow as comments; the tables above have all of them. `--schema-versions` also creates the versions table migration and turns on `enable_schema_versions`. An initializer that exists is kept.
