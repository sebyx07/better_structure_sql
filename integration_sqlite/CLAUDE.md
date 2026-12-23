# integration_sqlite/ (SQLite app)

A minimal Rails app (no `bin/`, run tasks with `bundle exec rake`) that uses the gem from the checkout
(`path: '..'`, own `Gemfile` and lockfile) to dump and load a SQLite schema. Databases are files under `db/`.

## Run it

- `bin/check` does **not** run this app. CI does, in the `integration-sqlite` job of `.github/workflows/ci.yml`:
  `bundle exec rake db:create db:migrate db:schema:dump_better`, then `bundle exec rake bss:round_trip`.
- `bss:round_trip` (`lib/tasks/round_trip.rake`) dumps development, loads the dump into the emptied test
  database, dumps again and fails unless both dumps are byte-identical and `sqlite_master` matches, once per
  output layout.
- The oracle for SQLite features is `spec/integration/sqlite_round_trip_spec.rb` at the root, with the
  fixtures in `spec/fixtures/sqlite_round_trip/`. `bin/check` runs it.

## Rules

- Output goes to `db/structure/`, a directory (`config/initializers/better_structure_sql.rb`).
- Tables come from the original `CREATE TABLE` text in `sqlite_master`, so foreign keys stay inline and
  there is no foreign key section.
- Dump files under `db/` are gem output, never edited by hand.
