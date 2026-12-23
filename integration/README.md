# PostgreSQL integration app

A small shop on Rails and PostgreSQL that uses the gem from this checkout. It is what CI migrates, dumps and
loads end to end, the app behind `bin/dev`, and an example of real output: browse [`db/schema/`](db/schema/).

## Run it

From the repository root, `bin/setup` once and then `bin/dev`: the web UI is on
<http://127.0.0.1:3000/better_structure_sql/schema_versions>. With nothing but Docker: [DOCKER.md](../DOCKER.md).

Against any PostgreSQL server:

```bash
cd integration
bundle install
export DB_HOST=127.0.0.1 DB_PORT=5432 DB_USERNAME=postgres DB_PASSWORD=postgres
bin/rails db:prepare       # creates the databases, loads db/schema/, adds sample data
bin/rails bss:round_trip   # dump, load into the test database, dump again, compare
```

`bss:round_trip` empties the test database. It checks every output layout: both dumps must be byte-identical and
both databases must answer the catalog queries of `spec/support/postgresql_fingerprint/` the same way. The dumps
stay in `tmp/round_trip/`.

| Variable | Default | Meaning |
|---|---|---|
| `DB_HOST`, `DB_PORT`, `DB_USERNAME`, `DB_PASSWORD` | `localhost`, `5432`, `postgres`, `postgres` | Server |
| `DB_NAME` | `better_structure_sql_development` | Development database; the test database is `<DB_NAME>_test` |
| `SCHEMA_OUTPUT_PATH` | `db/schema` | Where the dump goes; a path ending in `.sql` gives one file |
| `INCLUDE_COMMENTS`, `INCLUDE_TRIGGERS`, ... | the gem's defaults | `false` leaves one kind of object out |
| `REPLACE_DEFAULT_DUMP`, `REPLACE_DEFAULT_LOAD` | `true` | `false` gives `db:schema:dump` and `db:schema:load` back to Rails, which calls `pg_dump` and `psql` |

Unset `DATABASE_URL` first: Rails prefers it to `DB_NAME`, also for `db:drop`.

## What the migrations show

Extensions, enums, composite types, domains, functions, triggers, views, materialized views, partial and expression
indexes, and 50 generated tables that make the dump span several files.
`20250401000001_create_documents_showcase.rb` adds what is easy to lose in a dump: a collation, an aggregate, text
search, extended statistics, a replica identity, a rule, row level security, and comments on all of them.

## Change the schema

Add a migration, then regenerate `db/schema/` from an empty database and commit both. `db:migrate` loads an existing
`db/schema/` into an empty database first, so delete it before:

```bash
export DB_NAME=my_shop
rm -rf db/schema && bin/rails db:drop db:create db:migrate
```
