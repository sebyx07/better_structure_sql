# Getting started

Install the gem, let Rails write its schema dump with it, and commit the result.

## Install

```bash
bundle add better_structure_sql
rails generate better_structure_sql:install
rails db:migrate
```

The generator writes `config/initializers/better_structure_sql.rb`, with `replace_default_dump` and `replace_default_load` on. From then on Rails' own tasks use the gem:

| Task | Does |
|---|---|
| `db:migrate`, `db:schema:dump` | Write `db/structure.sql` |
| `db:schema:load`, `db:setup`, `db:prepare`, `db:test:prepare` | Load it |

`db:migrate` writes the dump even when no migration is pending, so the third command already gave you one. It is made from your development database: migrate that fully first.

## Check and commit

```bash
rails db:test:prepare     # builds the test database from the dump, which proves that it loads
rails db:schema:doctor    # lists what your database has and the dump leaves out
git add db/structure.sql config/initializers/better_structure_sql.rb Gemfile Gemfile.lock
```

From now on commit a migration together with the dump that it changes.

| You had | Do this too |
|---|---|
| `db/schema.rb` | Delete it, and more: [From schema.rb to structure.sql](migration-guides/from-schema-rb-to-structure-sql.md) |
| Rails' own `db/structure.sql` | The first dump rewrites the whole file. Commit it on its own |
| An earlier version of this gem | [Upgrading](upgrading.md) |

## Databases

The database is detected from the connection. The driver gem has to be in your Gemfile, where `rails new` puts it. No `pg_dump`, `mysqldump` or `sqlite3` binary is needed.

| Connection adapter | Database | Driver gem |
|---|---|---|
| `postgresql`, `postgis` | PostgreSQL | `pg` |
| `mysql2`, `trilogy` | MySQL, MariaDB | `mysql2` or `trilogy` |
| `sqlite3` | SQLite | `sqlite3` |

The minimum versions of Ruby and Rails are in the [gemspec](../better_structure_sql.gemspec), the database versions tested in [`ci.yml`](../.github/workflows/ci.yml).

## Try it next to your current dump

Skip the generator, and write to another path:

```ruby
# config/initializers/better_structure_sql.rb
BetterStructureSql.configure do |config|
  config.output_path = 'db/better_structure.sql'
end
```

```bash
rails db:schema:dump_better
```

Rails' own tasks do what they did before. Only the tasks of the gem, such as `db:schema:dump_better` and `db:schema:load_better`, use it.

## Next steps

| You want | Read |
|---|---|
| CI to fail when the dump is out of date | [Drift check in CI](guides/drift-check.md) |
| One file per table, or help with merge conflicts | [Large schemas and merge conflicts](guides/large-schemas.md) |
| A history of the schema, in the database | [Schema versions](schema_versions.md) |
| Every option | [Configuration](configuration.md) |
| Help with a message | [Troubleshooting](troubleshooting.md) |
