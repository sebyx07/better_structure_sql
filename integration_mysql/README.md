# MySQL and MariaDB integration app

A small shop on Rails that uses the gem from this checkout, with `mysql2` or `trilogy`. CI migrates, dumps and loads
it end to end. Real output: [`db/schema/`](db/schema/).

## Run it

With nothing but Docker, from the repository root: `docker compose -f docker-compose.mysql.yml up`
(see [DOCKER.md](../DOCKER.md)). Against any server:

```bash
cd integration_mysql
bundle install
export DB_HOST=127.0.0.1 DB_PORT=3306 DB_USERNAME=root DB_PASSWORD=root
bin/rails db:prepare               # creates the databases, loads db/schema/
bin/rails bss:round_trip           # dump, load into the test database, dump again, compare
bin/rails bss:fixture_round_trip   # the same for every file of spec/fixtures/mysql_round_trip/
```

The committed `db/schema/` is MySQL's. On MariaDB run `rm -rf db/schema` first: `db:prepare` then runs the migrations.

Both tasks check every output layout: both dumps must be byte-identical and every `SHOW CREATE` must match. The dump is
loaded from a session in another time zone and with `latin1` as its character set, which would change the `TIMESTAMP` defaults and the text of a dump that relies on them. `bss:round_trip` also checks that a load that fails leaves the session as it was.
They empty the databases they load into. The dumps stay in `tmp/round_trip/`.

| Variable | Default | Meaning |
|---|---|---|
| `DB_ADAPTER` | `mysql2` | Driver: `mysql2` or `trilogy`. Set during `bundle install`, only that driver is installed |
| `DB_HOST`, `DB_PORT`, `DB_USERNAME`, `DB_PASSWORD` | `localhost`, `3306`, `root`, empty | Server |
| `DB_NAME` | `better_structure_sql_mysql_development` | Development database; the test and fixture databases are named after it, so another name lets several people share a server |
| `FIXTURE` | all fixtures | One file for `bss:fixture_round_trip` |
| `SCHEMA_OUTPUT_PATH` | `db/schema` | Where the dump goes; a path ending in `.sql` gives one file |
| `INCLUDE_COMMENTS`, `INCLUDE_EVENTS`, ... | the gem's defaults | `false` leaves one kind of object out |
| `REPLACE_DEFAULT_DUMP`, `REPLACE_DEFAULT_LOAD` | `true` | `false` gives `db:schema:dump` and `db:schema:load` back to Rails, which calls `mysqldump` and `mysql` |

Unset `DATABASE_URL` first: Rails prefers it to `DB_NAME`, also for `db:drop`.

`mysql2` compiles against the MySQL client headers (`libmysqlclient-dev` on Debian and Ubuntu); `trilogy` needs none.

## Fixtures

A fixture is SQL as the `mysql` client takes it, `DELIMITER` included. One that not every server accepts says so in its
first line: `-- requires mysql`, `-- requires mariadb` or `-- requires mysql >= 8.4`.

## What the migrations show

`20250201000001_create_mysql_feature_showcase.rb`: generated columns, functional, prefix and FULLTEXT indexes, composite
foreign keys, CHECK constraints, ordered triggers, nested `BEGIN ... END`, charsets and collations.
`20250401000001_create_audit_logs_showcase.rb`: a partitioned table, a scheduled event, and comments.

## Change the schema

Add a migration, then regenerate `db/schema/` from an empty database and commit both. `db:migrate` loads an existing
`db/schema/` into an empty database first, so delete it before:

```bash
export DB_NAME=my_shop
rm -rf db/schema && bin/rails db:drop db:create db:migrate
```
