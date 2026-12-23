# SQLite integration app

A small Rails app, without a web server or a `bin/`, that uses the gem from this checkout. CI migrates, dumps and loads
it end to end. Real output: [`db/structure/`](db/structure/).

```bash
cd integration_sqlite
bundle install
bundle exec rake db:prepare       # creates db/*.sqlite3, loads db/structure/
bundle exec rake bss:round_trip   # dump, load into the test database, dump again, compare
```

`bss:round_trip` checks every output layout: both dumps must be byte-identical and `sqlite_master` must hold the same SQL
in both databases. The dumps stay in `tmp/round_trip/`.

## What the migrations show

`20250201000001_create_sqlite_feature_showcase.rb`: AUTOINCREMENT, WITHOUT ROWID, STRICT, generated columns, collations,
CHECK constraints, composite foreign keys, partial and expression indexes.
`20250401000001_create_notes_search_showcase.rb`: an FTS5 virtual table and the triggers that fill it.

SQLite cannot add a foreign key or a CHECK constraint to an existing table, so the migrations write them in
`CREATE TABLE`, and the dump keeps that statement as SQLite stores it.

## Change the schema

Add a migration, then regenerate `db/structure/` from an empty database and commit both. `db:migrate` loads an existing
`db/structure/` into an empty database first, so delete it before:

```bash
rm -rf db/structure db/*.sqlite3 && bundle exec rake db:create db:migrate
```
