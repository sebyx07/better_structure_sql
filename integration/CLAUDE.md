# integration/ (PostgreSQL app)

A minimal Rails app that uses the gem from the checkout (`gem 'better_structure_sql', path: '..'`, own
`Gemfile` and lockfile) to dump and load a real PostgreSQL schema, and hosts the engine's web UI.

## Run it

- `bin/dev [--detach]` from the repo root boots it on http://127.0.0.1:3000 against the `bss-pg` container;
  `bin/stop` stops it. `bin/dev` ignores `DATABASE_URL`.
- `bin/check` does **not** run this app. CI does, in the `integration` job of
  `.github/workflows/ci.yml`, through `.github/scripts/integration-app.sh`: migrate from scratch, load the
  dump into an empty database, dump again, then `bss:round_trip`. Locally, from the repo root, on a throwaway
  server of its own (it refuses any other, because it drops databases):
  `.github/scripts/database.sh start 5414=postgres:14-alpine`, then
  `.github/scripts/integration-app.sh integration 5414=postgres:14-alpine postgresql`, and
  `docker rm --force --volumes db-5414` when done.
- `bin/rails bss:round_trip` dumps development, loads the dump into the emptied test database, dumps again
  and fails unless dumps and catalogs match, once per output layout. `lib/tasks/round_trip.rb` holds the
  steps for all three integration apps. The oracle for PostgreSQL features is
  `spec/integration/postgresql_round_trip_spec.rb` at the root.

## Rules

- Connection from `config/database.yml`: `DB_HOST`, `DB_PORT`, `DB_USERNAME`, `DB_PASSWORD`, `DB_NAME`,
  `DB_TEST_NAME`. Gem options from env in `config/initializers/better_structure_sql.rb`
  (`MULTI_FILE_SCHEMA`, `SCHEMA_OUTPUT_PATH`, `INCLUDE_*`, `REPLACE_DEFAULT_*`). An exported `DATABASE_URL`
  replaces the development database, also for `db:drop`: unset it before running a task here.
- `db/schema/` is gem output, committed as an example of `file_layout = :per_object`: regenerate it with a dump, never edit it by hand.
- A schema feature added here also belongs in the root round-trip fixture directory
  (`spec/fixtures/postgresql_round_trip/`).
