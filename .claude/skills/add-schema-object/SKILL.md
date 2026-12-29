---
name: add-schema-object
description: Use when adding or extending a database object type in the schema dump — a new generator, introspection query, dump section or adapter capability (e.g. partitions, rules, policies, comments, a MySQL or SQLite equivalent of a PostgreSQL feature).
---

# Add or extend a dumped object type

One dumped object flows **adapter module → generator → `SectionBuilder` → `Dumper` → `FileWriter`**. There is one pipeline: the single-file and the multi-file dump render the same sections, so nothing is wired twice.

Mirror the nearest existing type. Statement comes whole from the server: triggers (`adapters/postgresql/triggers.rb`, `generators/trigger_generator.rb`). Statement built from catalog columns: sequences. Paths of Ruby files below are under `lib/better_structure_sql/` unless they start with `lib/` or `spec/`.

## Extending a type that exists

Steps 1, 2 and 3, then 7. No wiring.

## Adding a new type

1. **Failing check first.**
   - PostgreSQL: a numbered file in `spec/fixtures/postgresql_round_trip/` that creates the object (edge cases included: a quoted name, a reserved word, a dependency on another object), and a file in `spec/support/postgresql_fingerprint/` that sees it: one `SELECT` returning sorted text lines. First line `-- requires server_version_num >= 180000` skips either on older servers. Run `bin/check files spec/integration/postgresql_round_trip_spec.rb` and watch it fail.
   - SQLite: a file in `spec/fixtures/sqlite_round_trip/`, checked by `spec/integration/sqlite_round_trip_spec.rb`.
   - MySQL, MariaDB: `spec/fixtures/mysql_round_trip/`, checked by `bss:fixture_round_trip` in `integration_mysql/` (how to run it: its `CLAUDE.md`).
   - Every database: `spec/generators/<object>_generator_spec.rb`, plain hash in, the whole SQL statement asserted.
2. **Adapter.** `adapters/<database>/<objects>.rb`: a module with `fetch_<objects>(connection)` returning an array of hashes with symbol keys.
   - One batched query for all objects, never one per table (MySQL's `SHOW CREATE` is the exception). A total `ORDER BY` (a unique key last), or a Ruby sort on one.
   - PostgreSQL: only `DUMPED_SCHEMA`, and skip objects an extension owns (`pg_depend.deptype = 'e'`). Prefer the server's deparse functions (`pg_get_*def`) to rebuilding SQL.
   - Values through `connection.quote`. Gate newer catalog columns on the server version.
   - Require and include the module in `adapters/<database>_adapter.rb`.
3. **Generator.** `generators/<object>_generator.rb` inherits `Generators::Base`; `generate(object)` returns one string ending in `;`. Built with `new(config, adapter)`: identifiers go through `quote_identifier` / `qualified_identifier`, a database difference through `dialect`. Never a connection, never a query. Require it in `lib/better_structure_sql.rb`.
4. **Default for the other databases.** `adapters/base_adapter.rb`: `fetch_<objects>(_connection) = []`, with a comment naming the hash keys, and `supports_<objects>? = false` when callers need the answer. The adapters that have the object override both. Nothing is added to an adapter that lacks it. Name the type in `OBJECT_TYPES` of `introspection.rb`.
5. **Section.**
   - `section.rb`: `Section::LAYOUT` gets the kind: title comment and the separator between statements.
   - `section_builder.rb`: a private method that returns a `Section` (or `nil` when its `include_*` option is off), and its place in `build`. The position is the load order: after everything it needs, before everything that needs it. Use `generate(GeneratorClass, objects, name: :table)` when the statement belongs to a table.
   - `directory:` names a `FileWriter::SECTION_DIRECTORIES` key. Reuse a neighbour's directory when the order allows it (rules share `09_triggers`). A new directory needs a new key there; its number must sort where `build` puts the section. `SchemaLoader` and `SchemaVersions` read the numbered directories by name and need no change.
   - Objects that depend on each other, or on views and functions, belong in the dependency-sorted runs (`type_sections`, `early_sections`, `late_sections`) with a `CreationOrder` key and an edge in `adapters/postgresql/dependencies.rb`.
6. **Option.** `include_<objects>` in `configuration.rb` (`TOGGLES` and default) and in `HIDING_TOGGLES` of `doctor.rb`, the initializer template `lib/generators/better_structure_sql/templates/better_structure_sql.rb`, a row in `docs/configuration.md`. Reuse an existing option when users would never toggle the two apart.
7. **Prove it.** `BSS_TEST_DB=bss_<name> bin/check files <every file you touched> spec/integration/postgresql_round_trip_spec.rb spec/better_structure_sql`. The round-trip spec loads the fixture, dumps, loads the dump into an empty database, dumps again, and compares bytes and fingerprints in both layouts.
8. **Docs.** `docs/changelog/unreleased.md`, `docs/upgrading.md`, the feature table in `docs/features/multi-database.md`, `docs/known-limits.md` and `adapters/<database>/coverage.rb` (the doctor) when they called it missing, `llms.txt`, the dump order table in the root `CLAUDE.md` when a section or directory was added.

## Stop when

- A database cannot express the object: its adapter keeps the empty default. Never emit SQL the producing database cannot load, never rescue a failed query into an empty list.
- A dump that was right and complete would change: `docs/versioning.md` calls that major, so it needs the owner's decision. Statements for objects that were left out before are fine, with a changelog line that says what the diff contains.
