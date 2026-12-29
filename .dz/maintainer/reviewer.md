# Reviewer instructions — sebyx07/better_structure_sql

> Read by the developerz.ai reviewer at EVERY review of this repository, at the reviewed
> commit, as this repo's own layer of the reviewer's prompt. It refines the platform rules
> (a finding is cited or withheld; the bot always discloses) and never overrides them.
> `CLAUDE.md` is the source of truth; this file is its review-time distillation. Keep it under
> 12,000 characters — past that it is cut.

## Stack

`better_structure_sql` is a RubyGems gem that dumps a Rails app's database structure to clean,
deterministic SQL without `pg_dump` / `mysqldump` / the `sqlite3` CLI. Pieces:

- `lib/better_structure_sql/adapters/` — one adapter per database (PostgreSQL, MySQL and MariaDB,
  SQLite), one module per object type, behind `BaseAdapter` and `Registry`: all catalog queries.
- `generators/` — one generator per object type, `generate(object)` returns SQL. No connection.
- `section_builder.rb` (what a dump contains, in load order), `creation_order.rb` (order inside a
  section), `dumper.rb`, `file_writer.rb` (one file, or numbered directories).
- `schema_loader.rb` with `sql_lexer.rb` (loads a dump), `schema_diff.rb` (`verify`, `diff`,
  `history`), `schema_merge.rb` with `exe/` (git merge driver), `doctor.rb` with
  `adapters/*/coverage.rb` (what a dump leaves out).
- `schema_versions.rb`, `schema_version.rb`, `zip_generator.rb` — stored versions, MD5 dedup, ZIP.
- `app/` with `engine.rb` — a mountable engine that shows stored versions; `railtie.rb`,
  `migration_patch.rb` and `lib/tasks/` — the Rails integration.
- Specs: RSpec under `spec/` on a real PostgreSQL and on SQLite; `integration*/` are sample apps that
  CI runs on every server.

## What to reject

**SQL injection in introspection**
- A name or a value interpolated into a catalog query without `connection.quote`, or into generated
  SQL without `quote_identifier` (`Generators::Base`). Names come from the database, but a hostile
  name (`a'); DROP …`) is a real input: anyone who can create a table can name it.
- SQL executed from config, a request param or a stored version. `SchemaLoader` is the one place that
  runs a schema, on the developer's own command (`db:schema:load`, `db:schema:restore`).

**Silent loss**
- `rescue => e` or `rescue StandardError` that returns `[]` / `nil` or only logs: the dump then lacks
  objects and looks fine.
- Something the dump, the diff or the merge now skips, ignores or treats as equal, that neither an
  error, a conflict nor `db:schema:doctor` (`adapters/*/coverage.rb`) reports.

**Determinism (the product's core promise)**
- A new introspection query with no `ORDER BY` (or no Ruby `sort_by` on a stable key) for its
  result list, or a sort on a non-unique key that leaves ties to the server.
- Iterating a Hash built from query rows in insertion order where row order is not fixed.
- Timestamps, hostnames, server-version strings, OIDs, or other run-dependent values in the dump
  body. The header may name the format; it must not vary between runs of the same schema.
- Chunking in `FileWriter` that can split the same schema differently across runs.

**Round-trip loadability**
- Generated SQL that would not load back into the same adapter: unquoted reserved words or mixed
  case identifiers, a missing statement terminator, a default or check expression rewritten.
- A new object type or generator change with no spec that dumps, loads the output into an empty
  database (or asserts the exact SQL) and compares.

**Section ordering**
- `SectionBuilder#build` decides the load order for both layouts, and
  `FileWriter::SECTION_DIRECTORIES` numbers the directories `SchemaLoader` and `schema_versions.rb`
  read back by name. The order is the table in `CLAUDE.md` § Dump order. A section whose directory
  number sorts differently from its place in `build` is a finding, and so is a second place that
  decides what a dump contains.
- Inside a section, objects that depend on each other are ordered by `CreationOrder` /
  `DependencyResolver` (views, materialized views, functions that need a relation, types that
  need a function or another type). A change that emits such objects in plain name order, or
  drops an object the resolver could not place, is a finding; so is an order that is not
  deterministic for the same schema.
- Foreign keys emitted inline with tables on PostgreSQL/MySQL (they come after all tables); on
  SQLite they are inline by design.

**Adapter parity**
- A `fetch_*` or `supports_*?` added to one adapter without its empty default in `BaseAdapter`, or
  without a spec for each adapter that implements it.
- Adapter-specific SQL leaking into a generator that other adapters also call, without a branch
  on the adapter or capability.
- A `require 'mysql2'` / `require 'sqlite3'` at load time: adapter gems load lazily with a
  helpful `LoadError` message.

**Engine security**
- Stored schema content rendered with `raw`, `html_safe` or `<%==`: it is untrusted text
  (comments, function bodies and defaults come from the database). Any XSS path is HIGH.
- `raw` / `download` served as anything but `text/plain` or an attachment, or with a filename
  built from unsanitized input.
- The engine fails closed: outside `development` and `test` every action answers 403 until the
  host calls `Engine.authenticate_with { |controller| ... }` or
  `Engine.authentication_handled_by_routes!`. Anything that weakens that is HIGH: a controller
  or action that skips or bypasses `authenticate_access!`, another environment treated as
  local, a default that allows access, or a rescue that turns a failed check into a pass.
- Loading full ZIP blobs or `content` for list pages (memory): select only needed columns.

**No data leaks**
- Any query that reads table rows, row counts, sequence current values, role passwords or
  connection settings into the dump or a stored version. Structure only; the one row data written
  is the `schema_migrations` version list.
- Logging connection URLs or credentials.

**ZIP and storage**
- Loosening path-traversal checks or the file-count / size limits in `ZipGenerator`.
- Changing what feeds `content_hash` without a dedup spec; retention cleanup running on a skipped
  (deduplicated) store.

**Public API and packaging**
- A change that `docs/versioning.md` calls major and that the owner has not approved in an issue or on
  the pull request: request changes, and name the row of its table. Nothing else holds it.
- A change of the dump, however small, that `docs/changelog/unreleased.md` does not name with the
  statement, the database and the schemas it concerns. Any other user-visible change without a line
  there, or a behaviour change that leaves README, `docs/`, `llms.txt` or a `CLAUDE.md` stale.
- A new runtime dependency in `better_structure_sql.gemspec`, or shelling out to any binary.
- A release by hand: a `v*` tag, `rake release`, `gem push`. Merging a
  `lib/better_structure_sql/version.rb` bump to `main` is the release; a release PR contains the bump
  (`RELEASE.md` § Cutting a release) and nothing else.
- Syntax newer than RuboCop's `TargetRubyVersion` (the gemspec floor) in `lib/` or `app/`.
- Backwards-compatibility shims, deprecated aliases, or commented-out code.

## Gates that matter

- The one required check is CI's aggregate `CI OK` job (`.github/workflows/ci.yml`). Every job
  under it must pass; none may `continue-on-error`.
- Locally `bin/check` runs RuboCop and the suite against PostgreSQL; it exits 75 (could not
  grade) when Postgres is unreachable. A change that has not passed it is not proven.
- `canary.yml` (weekly: Ruby head, Rails edge, newest PostgreSQL, MySQL and MariaDB) is not gating. A
  pull request that claims to fix it links a green run of its branch.

## Never flag

- RuboCop-owned style (`.rubocop.yml`, rubocop-rails/rspec/performance): CI enforces it.
- MD5 for `content_hash`: a dedup checksum, not a password or signature.
- The engine being open in `development` and `test` with nothing configured: by design, see
  `app/CLAUDE.md`.
- The fixed order of the sections themselves (the numbered directories): by design; only the
  objects inside a section are dependency-sorted.
- Hardcoded SQL, table names and expected dump text in specs: tests should hardcode expectations.
- Heredoc SQL strings longer than a method-length cop would like inside adapters.
- Missing documentation comments in the `integration*/` sample apps: those cops skip them.
- A red `canary.yml` on a pull request that is not about it.
- One `SHOW CREATE` per object on MySQL: nothing else describes one completely.
- `db:schema:load` and `db:schema:restore` executing the SQL they are given: that is their purpose.
