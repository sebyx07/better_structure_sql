# spec/ — RSpec

Root `CLAUDE.md` has the commands. This file: which database a spec runs on, what each directory proves, and what must never be mocked.

## Which database

| How you run | Database | Notes |
|---|---|---|
| `bin/check`, `bin/check files <spec>` | PostgreSQL: `DATABASE_URL` if exported, else `bss-pg` at `127.0.0.1:55432/better_structure_sql_test` | The gate |
| `BSS_TEST_DB=<name> bin/check ...` | Private database `<name>` on the same server, created on first use | Ignored when `DATABASE_URL` is exported |
| `BSS_MYSQL_URL=mysql2://root:root@127.0.0.1:<port>`, `DB_ADAPTER=mysql2`, `BUNDLE_GEMFILE=gemfiles/matrix.gemfile` | Adds a real MySQL server | For the MySQL parts of `schema_loader_spec.rb` and `schema_version_deduplication_spec.rb` in `spec/integration/`, which skip otherwise; the newest `matrix` row of `ci.yml` runs them |
| bare `bundle exec rspec` | In-memory SQLite from `config/database.yml` | PostgreSQL-only specs **skip**, they do not fail |
| `bin/check fast` | none | Only specs that do not load `rails_helper`, and nothing under `spec/integration/` |

- CI runs the suite both ways: PostgreSQL and the SQLite default (`locked` job in `.github/workflows/ci.yml`). A spec that loads `rails_helper` must pass on both, or skip itself explicitly with a reason when it needs PostgreSQL.
- **Green on SQLite proves nothing about the PostgreSQL dump.** After touching `lib/`, run on PostgreSQL.
- **Shared checkout = private database.** `rails_helper` replaces the schema versions table, and several specs drop and create databases named after yours. Two agents on one database corrupt each other's runs: each sets its own `BSS_TEST_DB`.
- `bin/check` forks one process per CPU, each with a clone of the prepared database, `<name>_worker_<n>` ([`bin/parallel-rspec`](../bin/parallel-rspec)). A spec that passes with `BSS_TEST_WORKERS=1` and fails without it shares something with another file.
- `BSS_PG_SERVERS="<url> <url>"` runs the specs that load `rails_helper` on each of those servers too.
- Exit 75 from `bin/check` = no database or no bundle. Nothing ran. `bin/setup`.

## Helpers

| File | Loads | Use for |
|---|---|---|
| `spec_helper.rb` | The gem, no Rails app, no connection | Generators, configuration, adapters on stubbed connections, pure classes |
| `rails_helper.rb` | A minimal Rails app (`Dummy::Application`), the connection from `config/database.yml` or `DATABASE_URL`, the engine, the `better_structure_sql_schema_versions` table as the real migration creates it, DatabaseCleaner, FactoryBot | Anything touching ActiveRecord, the engine or the dumper |

- `.rspec` requires `spec_helper` for every file; a spec needing the database requires `rails_helper` itself. That `require` line is what `bin/check fast` greps for.
- Every example, controller specs included, runs in a transaction that is rolled back.
- **Nothing may use a connection while a spec file is loaded**, only inside hooks and examples: the specs are loaded once, before the processes fork.
- `support/generator_context.rb`: the described generator with a PostgreSQL adapter that has no connection; `let(:adapter)` for another database.
- `support/deparse_judge.rb`: asks the server whether a text `stable_sql` rewrote still means the same, by comparing parse trees. The catalog fingerprint cannot tell: both sides go through `stable_sql`.
- `support/query_log.rb`: count queries with it. A subscriber of `sql.active_record` also hears the connections Rails opens in the background.
- `support/prepared_database.rb`: a database whose setup is slow is built once per server as a template, then cloned.
- Random order, `verify_partial_doubles`, `disable_monkey_patching!` (write `RSpec.describe`). Failures persist in `spec/examples.txt` for `--only-failures`.
- The app under test is built in `rails_helper.rb`. The full Rails apps are `integration*/` at the repo root.

## Layout

| Path | Proves | Database |
|---|---|---|
| `generators/` | Exact SQL text per object type, from plain hashes | no |
| `adapters/` | Queries and `supports_*?` flags on stubbed connections; `sqlite_adapter_spec.rb` also on a real in-memory SQLite | no, except `coverage_spec.rb` |
| `adapters/postgresql/` | The adapter's modules on a real server; skipped on SQLite | PostgreSQL |
| `configuration_spec.rb`, `better_structure_sql_spec.rb` | Validation, module API | no |
| `better_structure_sql/` | Dumper, creation order, file writer, manifest, loader, ZIP, schema versions, railtie | those that load `rails_helper` |
| `integration/postgresql_round_trip_spec.rb` | The oracle (below) | PostgreSQL only |
| `integration/postgresql_bystanders_spec.rb` | Objects a dump does not contain, around the whole fixture schema, do not change a byte of it | PostgreSQL only |
| `integration/sqlite_round_trip_spec.rb` | The oracle for SQLite: `fixtures/sqlite_round_trip/` through dump, load, dump in every layout | its own in-memory SQLite |
| `integration/fuzz_round_trip_spec.rb` | Generated schemas (`support/schema_fuzzer/`) through the same cycle; `BSS_FUZZ_SEED=<n>` repeats one | PostgreSQL, SQLite |
| `integration/schema_merge_migrations_spec.rb` | Random migrations on two branches: the merged dump is the one of a database that ran both, or a conflict; `BSS_MERGE_SEED=<n>` repeats one | PostgreSQL only |
| `integration/mysql_query_budget_spec.rb` | One `SHOW CREATE` per object, everything else constant | a MySQL server (`BSS_MYSQL_URL`) |
| `integration/query_budget_spec.rb` | A dump runs as many queries for 50 tables as for 5 | yes |
| `integration/` (others) | Loader, layouts, merge driver, deduplication, restore, boot | yes, except `boot_spec.rb` and `schema_merge_driver_spec.rb` |
| `controllers/`, `requests/`, `routing/`, `helpers/` | Engine, including the denied-access cases | yes |
| `tasks/` | Rake tasks against a temp `Rails.root` | yes |
| `factories/` | `schema_versions` factory | - |
| `fixtures/postgresql_round_trip/`, `support/postgresql_fingerprint/` | Input and comparison queries of the round trip (below) | - |
| `fixtures/mysql_round_trip/` | Input of `bss:fixture_round_trip` in `integration_mysql/` | - |

## The round-trip oracle

`integration/postgresql_round_trip_spec.rb` loads every file of `fixtures/postgresql_round_trip/` (in name order) into a source database, dumps it, loads the dump into an empty target database with `SchemaLoader` and dumps again. It asserts:

1. the load succeeds,
2. both dumps are **byte-identical**,
3. the catalog fingerprint is equal in both databases: every file of `support/postgresql_fingerprint/` is one `SELECT` returning text lines, and all lines are compared (`support/postgresql_catalog.rb`, which respells only the output of `pg_get_...` calls; names, comments and bodies are compared as they are),
4. the same for a multi-file dump loaded in directory order.

One file per object family in each directory; the number in a fixture's name is its load order. A first line `-- requires server_version_num >= 180000` skips a file on older servers.

Rules:

- New or changed PostgreSQL output: add the feature to a fixture file first, watch the spec fail, then fix `lib/`.
- A feature the fingerprint cannot see is not covered: add it to a file of `support/postgresql_fingerprint/` too, and check that the spec goes red without your fix.
- All fixture files share one schema: prefix object names so they cannot clash.
- Never edit the expected side to match a diff you have not explained. When the two dumps differ, the dump is wrong.
- Never stub the connection, `Introspection` or an adapter here or anywhere in `integration/`.
- It skips without PostgreSQL. A run where it was skipped does not count as verification; say so in the PR.

## Writing specs

| Change | Spec |
|---|---|
| Generator output | `generators/<name>_generator_spec.rb`: assert the whole statement, not a substring |
| Adapter query or flag | `adapters/<db>_adapter_spec.rb`; keep the three adapters' flags consistent |
| PostgreSQL feature end to end | a fixture file, a fingerprint file, the round-trip spec |
| Section order | `better_structure_sql/section_builder_spec.rb` + round-trip |
| Chunking, file and directory names | `better_structure_sql/file_writer_spec.rb` + round-trip |
| Function / view ordering | `better_structure_sql/creation_order_spec.rb` + round-trip |
| Storage, hashing, retention | `better_structure_sql/schema_versions_spec.rb`, `integration/schema_version_deduplication_spec.rb` |
| Web UI | `controllers/better_structure_sql/`, `requests/better_structure_sql/{engine,pages}_spec.rb` |
| SQLite behaviour | a file of `fixtures/sqlite_round_trip/`, plus `adapters/sqlite_adapter_spec.rb` |
| MySQL or MariaDB behaviour | a file of `fixtures/mysql_round_trip/`, checked by `bin/rails bss:fixture_round_trip` in `integration_mysql/`, plus `adapters/mysql_adapter_spec.rb` |

- Determinism: dump twice and compare whenever ordering is involved.
- Prefer dump -> load -> dump over inspecting text.
- Temp output goes in `Dir.mktmpdir`, removed in `after`. Never write into the repo's `db/`.
- No new `skip` without a reason that names the missing prerequisite. Never delete or skip a failing spec to get green.
- Specs that change global state restore it: `BetterStructureSql.reset_configuration`, `Engine.reset_authentication!`.
