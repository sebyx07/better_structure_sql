# lib/ — layers and ownership

Root `CLAUDE.md` has the invariants, the commands and the dump order table. This file: who owns what, and the rules that bite while writing code here.

Flow of one dumped object: **adapter -> generator -> `SectionBuilder` -> `Dumper` -> `FileWriter`**. Adding or extending an object type: skill `add-schema-object`.

## Layer rules

Paths are under `lib/better_structure_sql/`.

| Layer | File(s) | Rule |
|---|---|---|
| Entry | `../better_structure_sql.rb` | Requires everything eagerly except the adapters (`Registry` requires one on first use), `railtie` / `engine` (only with Rails), `SchemaVersion` (an `autoload`), and what only the rake files or `exe/` need: `tasks`, `schema_diff/tasks`, `schema_merge`. **Requiring the gem must not load `ActiveRecord::Base`**: Rails then ignores `config.active_record` settings of the host's initializers. `spec/integration/boot_spec.rb` checks it in a new process |
| Configuration | `configuration.rb` | New option: accessor and default, a `check` in `validate!`, the initializer template in `lib/generators/`, a row in `docs/configuration.md`. On/off options go in `TOGGLES` |
| Registry | `adapters/registry.rb` | Maps `connection.adapter_name` to an adapter. Builds a new one per call: an adapter remembers the server version and is thrown away after the dump. Requires the MySQL / SQLite driver gem lazily |
| Adapters | `adapters/base_adapter.rb`, `adapters/*_adapter.rb`, one module per object type in `adapters/{postgresql,mysql,sqlite}/` | **All catalog SQL of a dump lives here** (`SchemaLoader` asks about its own session and the tables that exist). `fetch_*(connection)` of an object type returns an array of hashes; `BaseAdapter` documents the keys. `dialect` replaces class checks |
| Facade | `introspection.rb` | `Introspection.fetch_*(connection)` for host apps, from its list of object types. The dump calls the adapter directly |
| Generators | `generators/` | Inherit `Generators::Base`, `generate(object)` -> one SQL string. Data in, text out: never a connection, never a query. Built with `new(config, adapter)` |
| Sections | `section.rb`, `section_builder.rb` | `SectionBuilder#build` is the only place that decides what a dump contains and in which order. A `Section` has a kind (`Section::LAYOUT`: title, spacing), a directory and `Statement`s (name, SQL, level) |
| Ordering | `creation_order.rb`, `dependency_resolver.rb`, `detached_parts.rb` | See below |
| Dumper | `dumper.rb` | Renders the sections as one file (`Section#to_sql` has the titles and blank lines), or by directory through `FileWriter` |
| FileWriter | `file_writer.rb` | `SECTION_DIRECTORIES`, both `file_layout`s, removal of files an earlier dump wrote. A dump that is killed leaves a complete directory or one that does not load: all files are written under temporary names first, and `_header.sql` says "interrupted" until the last one is in place. A per-object file name depends on nothing but its object and level |
| Loader | `schema_loader.rb`, `sql_lexer.rb` | Splits a dump into statements and executes them; an error names file, line and statement. Load order is byte order of directory, then file name |
| Diff | `schema_diff.rb`, `schema_diff/`, `schema_history.rb` | Compares two dumps by object key, never by position. Behind `verify`, `diff`, `history` and the web UI's compare page |
| Merge | `schema_merge.rb`, `schema_merge/`, `exe/better_structure_sql` | Git merge driver. Runs without Rails and without a database: keep its requires to the standard library, ActiveSupport and this gem's own files |
| Doctor | `doctor.rb`, `adapters/*/coverage.rb` | What a dump leaves out. A kind of object that starts to be dumped leaves `coverage.rb` |
| Map | `schema_map.rb` | `db:schema:map` |
| Tasks | `tasks.rb`, `schema_diff/tasks.rb`, `lib/tasks/*.rake` | Methods do the work; the rake files declare, print and set the exit status. Exit 0 done or nothing to do, 1 could not (`abort` with the next step); `verify` / `diff` use 1 for a difference, `doctor` for an error it found (`STRICT=1`: or a warning), and like `history` 2 for everything else (`Tasks.attempt`): no answer, a missing privilege, a bug with its backtrace |
| Events | `instrumentation.rb` | `dump`, `load`, `store` `.better_structure_sql`. A payload key is public API |
| ZIP | `zip_generator.rb` | Checks `MAX_FILES_IN_ZIP`, `MAX_UNCOMPRESSED_SIZE` and entry names before writing the first file. Loosening any of them needs a spec with a hostile archive |
| Versions | `schema_versions.rb`, `schema_version.rb`, `store_result.rb` | See below |
| Rails | `railtie.rb`, `migration_patch.rb`, `lib/generators/better_structure_sql/` | See below |
| Engine | `engine.rb` | Access-control registry; controllers in `app/` (`app/CLAUDE.md`) |

## Adapters

- One batched query per object type, never one per table. Build a lookup hash in Ruby. `spec/integration/query_budget_spec.rb` fails when the number of queries grows with the schema. The exception is MySQL: `SHOW CREATE` takes one object at a time, and nothing else describes a table, view, routine, trigger or event completely (`adapters/mysql/table_definition.rb` parses it).
- Every query ends in a total `ORDER BY`, or the result is sorted in Ruby on a unique key. Rows that tie differ between runs, which no unit spec catches.
- Values go through `connection.quote`. Never interpolate a name taken from the database into SQL unquoted.
- PostgreSQL dumps one schema: `Adapters::Postgresql::DUMPED_SCHEMA` (`public`). Objects owned by an extension are excluded. The dump runs read-only with pinned session settings (`adapters/postgresql/session.rb`): a new setting that changes deparsed SQL is pinned there.
- Text a `pg_get_...` function returns goes through `stable_sql` (`adapters/postgresql/deparse.rb`): the server prints `IN` lists, `BETWEEN` and negative constants differently after a reload. A new spelling needs a case in `spec/adapters/postgresql/deparse_spec.rb`, where the server itself judges that the meaning is the same; what the rule does not fully understand stays as printed.
- Partitions are not top-level tables: each is nested in its parent's hash, so `TableGenerator` emits it after the parent.
- What a database lacks: the empty default in `BaseAdapter`. Never SQL that the producing database cannot load, never a query rescued into `[]`.
- Newer syntax and catalog columns are gated on the server version, or read so that an older server gives NULL (`to_jsonb(row) -> 'column'`); the floors are the lowest rows of `ci.yml`.
- MySQL covers `mysql2`, `trilogy` and MariaDB (`mariadb?`). SQLite replays the text of `sqlite_master`, foreign keys included.

## Generators

- Identifiers: `quote_identifier` (doubles embedded quote characters; backticks on MySQL) and `qualified_identifier` (omits default schemas). Do not hand-roll quotes.
- Output is byte-stable: no `Hash` iteration whose order comes from the database, no `Time.now`, no version text.
- The spec asserts the exact statement (`spec/generators/<name>_generator_spec.rb`).

## Ordering

- `CreationOrder.for(adapter, connection)` asks `adapter.fetch_dependencies` once: what the server checks when the object is created, not what a body names (`adapters/postgresql/dependencies.rb`, `adapters/mysql/views.rb`). Exception: creating a materialized view runs its functions, so names in their string bodies are a hint for its place, never above a recorded dependency. The sequence of a serial or identity column counts as its table; in a dump `fetch_dependencies` runs before `fetch_sequences`. Keys: `relation:`, `function:`, `type:`, `collation:`, `text_search_*:`, `index:`, `statistics:`, and for parts of an object `default:`, `check:` (table or domain), `view_index:`, `view_statistics:` (materialized view).
- `type_sections` (`02_types`): collations, text search, types that need no routine and no relation. `early_sections` (`03_functions`): functions that need no relation, types that need a routine. `late_sections` (`08_views`): views, materialized views and everything that needs a relation.
- `with_needed`: a table or an index that needs a late object pulls it into its own directory, right before itself. Nothing is pulled when the fixed order can load.
- A part whose function needs its own object is `detached?`: `DetachedParts` takes it out, and it follows as a statement of its own after the function. Defaults, checks and exclusion constraints of a table (`TablePartGenerator`), defaults of a view, checks of a domain, indexes and statistics of a materialized view (`split_views`, `split_domains`, `split_materialized_views`). Partitions and children with another default get theirs back after it.
- `DependencyResolver` never recurses and is linear. A cycle does not raise: `cycles` names its members, the dump logs them, the doctor lists them.
- `Statement#level` is the longest dependency path inside the directory. Contract: sorting a directory by (level, name) is a valid load order. `section_builder_spec.rb` proves it on random schemas.
- `ordered_tables` sorts by name (`config.sort_tables` is accepted and ignored: old installers wrote it), then moves an inheritance child (`:inherits`) right after its last parent.
- Every adapter dumps the `schema_migrations` table and its INSERT; without them a loaded dump leaves every migration pending.

## Schema versions

- Table `better_structure_sql_schema_versions` (model `SchemaVersion`). `content_hash` is the MD5 of exactly the stored content.
- `SchemaVersions.store_current`: read the dump from disk -> hash -> **skip** when the latest version has the same hash and could be restored -> else store, then retention `cleanup!`. Cleanup runs only after a real store, never on a skip. Returns `StoreResult`.
- Multi-file: content is the concatenation in load order, plus a ZIP of the directory. Storing never changes the files on disk.
- `Dumper#dump(store_version: nil)`: `nil` follows `config.enable_schema_versions`; storing failures propagate. Rake and the Rails dump hook pass `store_version: false`.
- `SchemaVersions.restore(version, db_config:)` (task `db:schema:restore`, needs `CONFIRM=1`) checks, then purges. Stored versions in the purged database are lost. PostgreSQL and SQLite load it into a temporary database first, unless it matches `REACHES_OUT`. **Never on MySQL**: a statement there can name the real database. A refused restore must leave the real database as it was. The version is in a file before the purge; a failure or signal after it must say the database is gone, and name the file.
- Changing what is hashed, or when cleanup runs, needs a spec (`spec/integration/schema_version_deduplication_spec.rb`).

## Rails integration

- `Railtie.extend_rails` runs after the host's initializers and prepends everything in one place. The rake files are loaded by the engine, as Rails does for every engine.
- `MigrationPatch` always applies: `check_schema_file`, `schema_sha1` and `structure_load` accept a schema directory, and `maintain_test_schema!` loads the directory at `output_path` when the test database is out of date, `schema_format` is `:sql` and both `replace_default_*` options are off. It purges first: only in the test environment, only that environment's primary database, after Rails' protected-environment check.
- `replace_default_dump` / `replace_default_load` prepend onto `ActiveRecord::Tasks::DatabaseTasks`. `schema_dump_path`: the primary database -> `config.output_path`; others keep the Rails path, and one that has only a Ruby schema file keeps that; `SCHEMA=` wins. Both are skipped when `output_path` ends in `.rb`.
- These are prepends on Rails internals: a Rails upgrade can break them silently. The integration apps in CI are the check, not the unit specs.

## Errors

- Raise a class from `errors.rb`, with a message that says what to do. `SchemaLoader::LoadError` and `ZipGenerator::ZipError` are the local ones; all inherit `BetterStructureSql::Error`.
- No blanket rescue.
