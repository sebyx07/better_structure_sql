# Testing

## Run

```bash
bin/setup                                  # once: gems, PostgreSQL, test database
bin/check                                  # the gate: repo guards, rubocop, full rspec
bin/check fast                             # rubocop on changed files + specs that need no database
bin/check files spec/configuration_spec.rb # only the named files or directories
```

`bin/check` spreads the specs over one process per CPU, each with a database of its own; `BSS_TEST_WORKERS=1` runs them in one. It uses `DATABASE_URL` when exported, otherwise the PostgreSQL container `bin/setup` starts. Missing databases are created. The container keeps its data in RAM, so it is empty after a restart. Exit 75 means the environment is missing (run `bin/setup`); exit 1 means a check failed, and the output names the command to rerun.

The header comment of each script in [`bin/`](../bin) has all its options. Direct commands, when you need RSpec's own:

```bash
RAILS_ENV=test DATABASE_URL=postgresql://... bundle exec rspec spec/adapters --format documentation
bundle exec rubocop
```

## Round trip

The strongest check the project has: dump, load the dump into an empty database, dump again. The two dumps must be byte-identical, and the server must describe both databases the same way, which catches what is lost identically on both sides. It runs in every layout: one file, chunked files, one file per object.

| Database | Command | Input | Compares |
|---|---|---|---|
| PostgreSQL | `spec/integration/postgresql_round_trip_spec.rb`, part of `bin/check` | `spec/fixtures/postgresql_round_trip/`, loaded in name order | Dumps, and every query of `spec/support/postgresql_fingerprint/` (one `SELECT` per file, returning text lines) |
| SQLite | `spec/integration/sqlite_round_trip_spec.rb`, part of `bin/check` | `spec/fixtures/sqlite_round_trip/` | Dumps, and `sqlite_master` |
| MySQL, MariaDB | `bin/rails bss:fixture_round_trip` in `integration_mysql/`, run by CI | `spec/fixtures/mysql_round_trip/` | Dumps, and `SHOW CREATE` of every object |
| Any | `bss:round_trip` in each integration app, run by CI | The app's own migrations | The same |

A first line `-- requires server_version_num >= 180000` (PostgreSQL), `-- requires mariadb` or `-- requires mysql >= 8.4` skips a fixture on other servers.

`spec/integration/fuzz_round_trip_spec.rb` puts generated schemas through the same cycle, on PostgreSQL and SQLite. A failure prints the smallest schema it could find and its seed: `BSS_FUZZ_SEED=42` runs one seed, `BSS_FUZZ_RUNS=500` many. Without either it checks three fixed seeds, so a pull request does not fail over a schema it has nothing to do with; the canary draws random ones.

`spec/integration/schema_merge_migrations_spec.rb` does the same for the merge driver, on PostgreSQL: random migrations on two branches, and the merged dump must be the one of a database that ran both, or a conflict. `BSS_MERGE_SEED=42` runs one seed, `BSS_MERGE_RUNS=500` many.

The integration apps are separate Rails applications with their own `Gemfile`, not part of `bin/check`. How to run each one: its `CLAUDE.md`. For example:

```bash
cd integration_sqlite && bundle install && bundle exec rake db:create db:migrate bss:round_trip
cd integration_mysql && bundle install && DB_PORT=3306 bin/rails db:create db:migrate bss:round_trip bss:fixture_round_trip
```

## Layout

| Path | Covers | Needs a database |
|---|---|---|
| `spec/generators/` | One spec per SQL generator, fed plain hashes | no |
| `spec/adapters/` | Catalog queries and capability flags on stubbed connections; `spec/adapters/postgresql/` on a real server | `postgresql/` and `coverage_spec.rb` |
| `spec/better_structure_sql/` | Everything else in `lib/` | some |
| `spec/generators_rails/` | The install generator | no |
| `spec/controllers/`, `spec/requests/`, `spec/helpers/`, `spec/routing/` | Web UI engine | yes |
| `spec/tasks/` | Rake tasks | yes |
| `spec/integration/` | Round trips, loader, file layouts, merge driver, query budget, schema versions | yes |

`spec/spec_helper.rb` loads the gem without Rails. `spec/rails_helper.rb` boots a minimal Rails application, connects, and creates the schema versions table; a spec that requires it needs the database.

## Writing specs

| Change | Spec to add |
|---|---|
| New or changed generator output | `spec/generators/<name>_generator_spec.rb`: assert the exact SQL string |
| A database feature end to end | A fixture file that creates it. On PostgreSQL also a fingerprint file that sees it |
| Section order | `spec/better_structure_sql/section_builder_spec.rb` and a fixture where the order matters |
| File names, chunking | `spec/better_structure_sql/file_writer_spec.rb` |
| Schema version storage, hashing, retention | `spec/better_structure_sql/schema_versions_spec.rb` |
| Web UI | `spec/controllers/better_structure_sql/`; include the denied-access case |

Rules:

- Watch the spec fail before you fix the code.
- Assert whole statements, not substrings.
- Generated SQL must load back. Prefer a round trip to inspecting text.

More rules, for people and agents: [`spec/CLAUDE.md`](../spec/CLAUDE.md).

## Speed

`bin/bench` measures dump and load of a synthetic schema on PostgreSQL and SQLite: seconds, queries and allocated objects per phase, and peak memory. `spec/integration/query_budget_spec.rb` fails when the number of queries of a dump grows with the schema.

## CI

[`.github/workflows/ci.yml`](../.github/workflows/ci.yml) is the source of truth for the versions tested. It runs the spec suite and all three integration apps, and builds and installs the gem: a pull request on a selection of the servers, a push to `main` on every supported one. The jobs are described in [`.github/CLAUDE.md`](../.github/CLAUDE.md).
