# integration_mysql/ (MySQL and MariaDB app)

A minimal Rails app that uses the gem from the checkout (`path: '..'`, own `Gemfile` and lockfile) to dump
and load a MySQL or MariaDB schema through `mysql2` or `trilogy` (`DB_ADAPTER`).

## Run it

- `bin/check` does **not** run this app. CI does, in the `integration` job of `.github/workflows/ci.yml`
  (servers are its matrix; do not restate them), through `.github/scripts/integration-app.sh`. Locally, from
  the repo root, on a throwaway server of its own (it refuses any other, because it drops databases):
  `.github/scripts/database.sh start 3384=mysql:8.4`, then
  `.github/scripts/integration-app.sh integration_mysql 3384=mysql:8.4 trilogy`, and
  `docker rm --force --volumes db-3384` when done.
- `bin/rails bss:round_trip` dumps development, loads the dump into the emptied test database, dumps again
  and fails unless the dumps are byte-identical and `SHOW CREATE` output matches, once per output layout.
- `bin/rails bss:fixture_round_trip` does the same for every file of `spec/fixtures/mysql_round_trip/`, with
  both drivers. `FIXTURE=<path>` runs one, `DB_ADAPTER` one driver. **This is the oracle for MySQL and
  MariaDB features**: add the feature to a fixture first. A first line `-- requires mariadb` or
  `-- requires mysql >= 8.4` limits a file to those servers.
- The tasks alone: point `DB_HOST`, `DB_PORT`, `DB_USERNAME`, `DB_PASSWORD` at a server (`config/database.yml`)
  and unset `DATABASE_URL`, which would replace the development database, also for `db:drop`.
  `docker compose -f docker-compose.mysql.yml up mysql` at the root starts one.

## Rules

- View, routine, trigger and event definitions come from `SHOW CREATE ...`; the object list from
  `information_schema`. Foreign keys are a separate section, as on PostgreSQL.
- `db/schema/` is gem output, never edited by hand.
