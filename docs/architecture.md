# Architecture

How a dump is produced, and which file owns each step. The rules for changing the code are in [`lib/CLAUDE.md`](../lib/CLAUDE.md).

## Flow

```
rails db:schema:dump_better
   │
   ▼
Dumper ──► Adapters::Registry ──► PostgresqlAdapter | MysqlAdapter | SqliteAdapter
   │                                  fetch_* : one method per object type → arrays of hashes
   ├──► SectionBuilder ──► Generators::*      hash → SQL, one class per object type
   │        │        └───► CreationOrder      dependency order of types, functions and views
   │        ▼
   │    sections in load order
   │
   ├── one file ────► FileWriter
   ├── directory ───► FileWriter (numbered directories) ──► ManifestGenerator
   └── optional ────► SchemaVersions (store the result)
```

Both layouts render the same list of sections, so they contain the same objects in the same order. `SchemaLoader` does the reverse: it executes a file, or a directory's files in name order.

## Components

Paths are under `lib/better_structure_sql/` unless they say otherwise.

| Component | File | Responsibility |
|---|---|---|
| Configuration | `configuration.rb` | Options, defaults, `validate!` |
| Registry | `adapters/registry.rb` | Build the adapter for a connection, new for every dump |
| Adapters | `adapters/*_adapter.rb`, `adapters/{postgresql,mysql,sqlite}/` | Catalog queries, one module per object type; capability flags; session settings |
| Generators | `generators/` | One class per object type; `generate(hash)` returns SQL |
| SectionBuilder | `section_builder.rb`, `section.rb` | What a dump contains and in which order; titles and blank lines of a single file |
| CreationOrder, DependencyResolver | `creation_order.rb`, `dependency_resolver.rb` | Dependency order of everything from collations to views; objects that need each other |
| Dumper | `dumper.rb` | Render the sections as a file or a directory, store a version |
| FileWriter | `file_writer.rb` | Directory names, file layouts, atomic writes, removal of stale files |
| ManifestGenerator | `manifest_generator.rb` | `_manifest.json` statistics |
| SchemaLoader | `schema_loader.rb`, `sql_lexer.rb` | Split a dump into statements and execute them |
| SchemaDiff, SchemaHistory | `schema_diff.rb`, `schema_history.rb` | Difference between two dumps, per object; one object through all stored versions |
| SchemaMerge | `schema_merge.rb`, `exe/better_structure_sql` | Git merge driver: three dumps into one, per object |
| SchemaMap | `schema_map.rb` | One line per table, and a diagram |
| Instrumentation | `instrumentation.rb` | `ActiveSupport::Notifications` events |
| Doctor | `doctor.rb` | Objects a dump would miss, settings that do not work |
| SchemaVersions | `schema_versions.rb`, `schema_version.rb`, `store_result.rb` | Store, deduplicate, query, retention, restore |
| ZipGenerator | `zip_generator.rb` | Create, validate and extract ZIP archives |
| Railtie | `railtie.rb` | Replaces Rails' dump and load when configured |
| MigrationPatch | `migration_patch.rb` | Makes a schema directory work where Rails expects a file |
| Engine | `engine.rb`, `app/`, `config/routes.rb` | Web UI and its access control |
| Rails generators | `lib/generators/better_structure_sql/` | `install` and `migration` |
| Rake tasks | `lib/tasks/`, `tasks.rb`, `schema_diff/tasks.rb` | `db:schema:*` |

## Section order

`SectionBuilder#build` decides it. Each section belongs to one numbered directory of `FileWriter::SECTION_DIRECTORIES`; the number is the load order.

| Directory | Sections |
|---|---|
| `01_extensions` | Extensions; on SQLite the persistent PRAGMAs |
| `02_types` | Collations, text search dictionaries and configurations, then types and domains that need no function, table or view |
| `03_functions` | Functions that need no table or view, and the types that need one of those functions |
| `04_sequences` | Sequences |
| `05_tables` | Tables, each with its partitions. A function, type or view that a table needs is written right before the table |
| `06_indexes` | Indexes, extended statistics, table settings, and a function that an index needs |
| `07_foreign_keys` | Foreign keys (SQLite: inline in `CREATE TABLE`) |
| `08_views` | Views, materialized views, and the functions and types that need a table or view |
| `09_triggers` | Triggers, rules |
| `10_comments` | Comments |
| `11_policies` | Row level security |
| `12_events` | MySQL events |
| `20_migrations` | `schema_migrations` rows |

Objects are in name order unless one needs another. PostgreSQL reports what needs what in `pg_depend`, MySQL which views read which; SQLite accepts a view before the views it reads.

| Case | Written as |
|---|---|
| A column default calls a function that reads another table | The function moves from `08_views` to `05_tables`, right before the table |
| A default or `CHECK` calls a function that needs the same table | `ALTER TABLE` after that function |
| Objects need each other in a circle | In name order, and a log warning names them: no order loads. `db:schema:doctor` reports it as an error |

## Contracts

| Contract | Where it lives | Breaks when |
|---|---|---|
| One list of sections | `SectionBuilder#build` | Something else decides what a dump contains |
| Directory number = load order | `FileWriter::SECTION_DIRECTORIES`, `SchemaLoader` | A number sorts differently from the section's place in `build` |
| Deterministic output | Adapter queries have a total order; file splits depend only on content | A query returns catalog order, or output includes a timestamp or server version |
| Adapters return plain hashes | `BaseAdapter` documents the keys | A generator receives a connection or runs a query |
| What a database lacks is an empty list | Defaults in `BaseAdapter` | An adapter rescues a failing query instead |
| Content hash = MD5 of exactly the stored `content` | `SchemaVersions` | The hashed text and the stored text diverge: deduplication stops working |
| Web UI fails closed | `BetterStructureSql::ApplicationController#authenticate_access!` | A controller skips the `before_action` |

## Rails integration

`Railtie.extend_rails` runs once, after the application's initializers. The engine loads the rake files.

| Hook | Effect |
|---|---|
| `replace_default_dump` | Prepends to `ActiveRecord::Tasks::DatabaseTasks` so the SQL-format dump goes through `Dumper`; sets the schema format to `:sql` |
| `replace_default_load` | Prepends so the SQL-format load goes through `SchemaLoader` |
| `MigrationPatch.apply!` | Always applied. `DatabaseTasks`: the schema checksum, the schema-file check and `structure_load` accept a directory. `maintain_test_schema!`: delegates to Rails, with one exception. When both `replace_default_*` options are off, the schema format is `:sql` and `output_path` is a directory, it brings the test database up to date from that directory, then checks pending migrations. `maintain_test_schema = false` is respected |
| File watcher | With a `replace_default_*` option on, a running development server reloads its models when `output_path` changes, as Rails does for `db/structure.sql` |

## Security boundaries

| Boundary | Rule |
|---|---|
| Introspection SQL | Values go through `connection.quote`, identifiers through `quote_identifier` |
| ZIP extraction | An entry that resolves outside the target directory raises `ZipError`; file count and inflated size are capped |
| Web UI | Access check on every request; content escaped; `no-store` responses |
| Dump content | Structure only: no table data, no credentials |
