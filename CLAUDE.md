# CLAUDE.md

Keep this file under 12,000 characters, the loader cuts the rest. Move detail into scoped guidance, never raise the cap.

## Non-negotiables

1. **Pure Ruby.** Never shell out to `pg_dump`, `mysqldump`, `sqlite3`, `psql` or any binary.
2. **Deterministic.** Same schema = byte-identical dump on every run, machine and server version. Every introspected list has an `ORDER BY` or a Ruby sort; no timestamps, no version comments, no hash-order iteration.
3. **Round trip.** dump -> load into an empty database -> dump is byte-identical and the catalogs match. Oracle: `spec/integration/postgresql_round_trip_spec.rb`, which loads every file of `spec/fixtures/postgresql_round_trip/` and compares every query of `spec/support/postgresql_fingerprint/`. A PostgreSQL feature is done when both directories cover it and the spec is green.
4. **Structure only.** Never dump or store table data, sequence values or credentials. The one exception is the `schema_migrations` version list.
5. **Quoted SQL.** Values reach introspection queries through `connection.quote`; generated identifiers go through `Generators::Base#quote_identifier`.
6. **Adapters.** PostgreSQL is the primary target. SQLite oracle: `spec/integration/sqlite_round_trip_spec.rb` with `spec/fixtures/sqlite_round_trip/`. MySQL and MariaDB (`mysql2`, `trilogy`): `bss:fixture_round_trip` in `integration_mysql/` with `spec/fixtures/mysql_round_trip/`, run by CI. No driver is a gemspec dependency: `Adapters::Registry` requires the one the application has, and raises with install instructions.

Floors (Ruby, Rails) live in the gemspec; the dev Ruby is `.ruby-version`. Tested versions live in `.github/workflows/ci.yml`. Never restate them in docs.

## Never

- Use git worktrees. Work in this checkout; parallel agents split into disjoint file sets.
- `git add -A` / `git add .` / `git stash`. Stage by path: others work in this tree.
- `gem push`, `rake release`, or create a `v*` tag by hand. Release = merge a `version.rb` bump (`RELEASE.md`).
- Swallow errors: no blanket `rescue StandardError` / `rescue => e` that returns `[]`, `nil` or logs and continues. A dump silently missing objects is worse than a failed one. Rescue the specific class, or let it raise.
- Add backwards-compat shims, deprecated aliases, dead-code comments or speculative abstractions.
- Mock the database in `spec/integration/` or the round-trip spec.
- Hardcode version matrices (Ruby, Rails, PostgreSQL, MySQL) in docs, README or comments. Point at `ci.yml`.
- Decide what a dump contains, or its order, anywhere but `SectionBuilder#build` (see Dump order).
- Change dump output silently: it is a diff in every user's repository. Say what it contains in `docs/changelog/unreleased.md` and `docs/upgrading.md`.
- Weaken the gate (rubocop config, `skip`, deleting a failing spec) to get green.
- Merge a change that `docs/versioning.md` calls major without the owner's decision.
- Call a red canary fixed, or "no change needed", without a newer green run: steps in the header of `.github/workflows/canary.yml`.

## Stack and guidance

`better_structure_sql` is a Ruby gem for Rails. It reads the database catalog through ActiveRecord and writes `db/structure.sql` or a numbered SQL directory. Optional: schema versions stored in the database, and a mountable engine to browse them.

| Touching | Also read (auto-loads there) |
|---|---|
| `lib/` | [`lib/CLAUDE.md`](lib/CLAUDE.md): layer ownership, adapter and generator rules, ordering |
| `spec/` | [`spec/CLAUDE.md`](spec/CLAUDE.md): database isolation, helpers, round-trip spec |
| `.github/`, `RELEASE.md`, `lib/better_structure_sql/version.rb` | [`.github/CLAUDE.md`](.github/CLAUDE.md): CI jobs, canary, release lane |
| `app/`, `config/routes.rb` | [`app/CLAUDE.md`](app/CLAUDE.md): engine access control, escaping |

`AGENTS.md` links here. User reference: `README.md`, `docs/` (index: `docs/README.md`), `llms.txt`. What is in scope: `docs/idea/direction.md`.

**Finding code:** ask the `ulsp` MCP server before grep: `explore`, `impact`.

## Commands

| Task | Command |
|---|---|
| Install | `bin/setup`: Ruby, both bundles (gem + `integration/`), PostgreSQL, test database. Idempotent. Uses `DATABASE_URL` if exported, else docker container `bss-pg` on `127.0.0.1:55432` |
| Pre-PR gate | `bin/check`: repo guards, rubocop and full rspec on PostgreSQL, one process per CPU (`BSS_TEST_WORKERS=1`: serial) |
| Inner loop | `bin/check fast`: repo guards, rubocop on files changed vs `origin/main`, and specs that need no database. Skips `spec/integration/` and specs that load `rails_helper` |
| Named files | `bin/check files <paths>`: rubocop on Ruby files, rspec on `*_spec.rb` files, directories included; no repo guards |
| Private database | `BSS_TEST_DB=<name> bin/check ...`: own database on the `bss-pg` server, created on first use. Required when agents share a checkout |
| Single spec | `bin/check files spec/path_spec.rb`, or `RAILS_ENV=test DATABASE_URL=postgresql://... bundle exec rspec spec/path_spec.rb:LINE` |
| Rerun failures, lint fix | the `rerun:` lines `bin/check` prints; `bundle exec rubocop -a <file>` |
| Speed | `bin/bench [--tables N] [--adapter postgresql\|sqlite] [--directory]`: dump and load of a synthetic schema |
| Web UI | `bin/dev [--detach]`: boots `integration/` on http://127.0.0.1:3000/better_structure_sql/schema_versions (ignores `DATABASE_URL` on purpose) |
| Stop | `bin/stop [--keep-db]`: stops the `bin/dev` server, and the container if `bin/setup` started it (its data is in RAM and gone) |
| Integration apps | `integration/` (PostgreSQL), `integration_mysql/`, `integration_sqlite/`: separate Rails apps, each with a `CLAUDE.md`. Not in `bin/check`; CI runs them (`integration*` jobs) |
| Docs site | `cd site && npm ci && npm run lint && npm test && npm run build` (Node from `site/.nvmrc`) |

**Exit codes:** 0 green. **75 = environment missing (Ruby, gems, docker, PostgreSQL): nothing was graded.** Run `bin/setup` and rerun; never report 75 as a failing change, never as a pass. 1 = a check is red. 2 = wrong arguments.

Changed `Gemfile`, the gemspec or a lockfile: `bin/setup` before `bin/check`.

## Architecture

One reason to change per class. Flow: **adapter -> generator -> `SectionBuilder` -> `Dumper` -> `FileWriter`**; `SchemaLoader` with `SqlLexer` is the way back. Every layer, its files and its rules: `lib/CLAUDE.md`.

- Adapters hold all catalog queries of a dump and return hashes. Generators turn a hash into SQL and never see a connection.
- `introspection.rb` is a facade for host apps; the dump does not use it.
- `schema_diff.rb` is behind `db:schema:verify`, a CI gate in users' projects; `schema_merge.rb` is a git merge driver that runs without Rails.
- The engine (`app/`) **fails closed**: outside development and test every request is 403 until the host calls `Engine.authenticate_with` or `Engine.authentication_handled_by_routes!`.
- Errors: raise a class from `errors.rb` (`ConfigurationError`, `SchemaVersionError`, ...), with a message that says what to do.

## Dump order (a contract)

`SectionBuilder#build` decides it, `FileWriter::SECTION_DIRECTORIES` numbers the directories the same way, `SchemaLoader` loads them by name.

| Directory | Sections, in order |
|---|---|
| `_header.sql` | `SET ...` on PostgreSQL, `PRAGMA` on SQLite, `SET foreign_key_checks = 0` on MySQL; then `SET search_path` on PostgreSQL |
| `01_extensions` | Extensions (persistent PRAGMAs on SQLite) |
| `02_types` | Collations, text search, then types that need no function or relation |
| `03_functions` | Functions that need no relation (defaults, checks and indexes may call them), types that need one of them |
| `04_sequences` | Sequences. An ordinary auto-increment key has none, it is `bigserial` in its table, unless the table needs something that uses it |
| `05_tables` | Tables by name, partitions nested in their parent, inheritance children after their parents. A function, type or view that a table needs comes right before it |
| `06_indexes` | Indexes, extended statistics, table settings, and a function that an index needs |
| `07_foreign_keys` | Foreign keys. MySQL has these and the indexes inside `CREATE TABLE`, SQLite the foreign keys: no section |
| `08_views` | Views, materialized views, and functions and types that need a relation, as **one** dependency-sorted sequence |
| `09_triggers` | Triggers, rules |
| `10_comments` | Comments |
| `11_policies` | Row level security |
| `12_events` | MySQL events |
| `20_migrations` | `schema_migrations` INSERT |

- Both layouts render the same `Section`s. A new kind needs its place in `build`, a line in `Section::LAYOUT` and a directory of `SECTION_DIRECTORIES`: skill `add-schema-object`.
- Output mode comes from the path: no extension or a trailing `/` = directory; `.sql` / `.rb` = single file.
- Only PostgreSQL schema `public` is dumped (`Adapters::Postgresql::DUMPED_SCHEMA`).

## Conventions

- Match nearby code. Rubocop is the style authority (`.rubocop.yml`): single quotes, `# frozen_string_literal: true`.
- Test first: generator specs assert the whole SQL statement, not a substring.
- User-visible change: `docs/changelog/unreleased.md` (absolute links only: the page becomes the GitHub release). Options, tasks or output changed: `README.md`, `docs/` (the site renders its user pages), `llms.txt`.
- Which version number a change needs, and what is public API: `docs/versioning.md`.
- Plans: `docs/plans/<YYYY>/<MM>/<DD>/<1NN>-<slug>/` (`/planx`, skill `plan-slices`). One-file fix: no plan.
- Before a PR that touches `lib/` or `app/`: agent `dump-reviewer`. Verification tiers: skill `verify-change`.

## Pull requests

- **`CI OK` is the required check**: the aggregate job of `ci.yml`; every job must pass, cancelled counts as failed, and so does skipped unless the change is docs-only. Live rules: `gh api repos/sebyx07/better_structure_sql/rulesets`. Never restate the list.
- **A PR body claims only what the diff does.** Say what you verified, and what you could not.
- One concern per PR. Keep it a draft (or `WIP` in the title) until ready: merge it on green CI, comments resolved.
- Fill `.github/PULL_REQUEST_TEMPLATE.md`. `bin/check` green on the tree the PR actually contains.

## Release lane

Merging a PR that changes `BetterStructureSql::VERSION` **is** the release: `.github/workflows/release.yml` runs the full CI, publishes to RubyGems, then creates the tag and the GitHub release from `docs/changelog/<version>.md`. A merge without a bump publishes nothing. Steps: `RELEASE.md`; prepare with `/release`.

## AI-maintained

This repository is run by the developerz.ai maintainer agent; policy in `.dz/` (`.dz/README.md`, `.dz/maintainer/maintainer.yml`, `.dz/maintainer/reviewer.md`, `.dz/schedules/`). It triages issues, reviews every PR and **merges only its own and Dependabot's on green**, so soak and review happen before the push, not after. Outside changes to `.github/`, `bin/`, the gemspec or `VERSION` stay with the owner; a major change waits for the owner's yes, in an issue or on the pull request.
