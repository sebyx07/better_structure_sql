# Installation

## Requirements

| Need | Where it is stated |
|---|---|
| Ruby and Rails | Minimum versions: [`better_structure_sql.gemspec`](../better_structure_sql.gemspec) |
| Database servers | Versions tested: [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) |
| Database gem | `pg` comes with this gem; MySQL needs `mysql2` or `trilogy`, SQLite needs `sqlite3` in your Gemfile |

No `pg_dump`, `mysqldump` or `sqlite3` binary is needed.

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

`db:migrate` writes the dump even when no migration is pending. Commit it:

```bash
git add db/structure.sql config/initializers/better_structure_sql.rb
rails db:test:prepare       # proves that the dump loads
```

Coming from `db/schema.rb`: [From schema.rb to structure.sql](migration-guides/from-schema-rb-to-structure-sql.md). Coming from Rails' own `structure.sql`: the first dump rewrites the whole file, in the format shown in the [README](../README.md).

## Try it without touching Rails' tasks

```ruby
# config/initializers/better_structure_sql.rb
BetterStructureSql.configure do |config|
  config.output_path = 'db/better_structure.sql'
end
```

```bash
rails db:schema:dump_better
```

With both `replace_default_*` options off, Rails' own tasks do what they did before: only the tasks of the gem, such as `db:schema:dump_better` and `db:schema:load_better`, use it.

## Next steps

| You want to | Read |
|---|---|
| One file per table, fewer merge conflicts | [Large schemas and merge conflicts](guides/large-schemas.md) |
| CI to fail when the dump is out of date | [Drift check in CI](guides/drift-check.md) |
| To know what your dump leaves out | [`db:schema:doctor`](usage.md#check-what-a-dump-leaves-out) |
| A history of the schema, in the database | [Schema versions](schema_versions.md) |
| Every option | [Configuration](configuration.md) |

## Databases

The adapter is chosen from `ActiveRecord::Base.connection.adapter_name`:

| Connection adapter | Database | Extra gem |
|---|---|---|
| `postgresql`, `postgis` | PostgreSQL | none |
| `mysql2`, `trilogy` | MySQL, MariaDB | the driver you use |
| `sqlite3` | SQLite | `sqlite3` |

Any other adapter raises `BetterStructureSql::AdapterError`. What each database dumps: [Database adapters](features/multi-database.md).

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `The database has tables of this schema already` | A schema loads into an empty database: `rails db:drop db:create db:schema:load`. To update the one you have, run `rails db:migrate`. |
| `rails db:schema:dump` still calls `pg_dump` | Set `config.replace_default_dump = true`; check that `output_path` does not end in `.rb`. |
| `MySQL support requires the mysql2 gem` (or `the trilogy gem`), `SQLite support requires the sqlite3 gem` | Add the named gem to your Gemfile. |
| `Unsupported database adapter` | Only PostgreSQL, MySQL and SQLite connections are supported. |
| `Schema versioning is not enabled.` | Set `config.enable_schema_versions = true`. |
| `Schema versions table does not exist` | `rails generate better_structure_sql:migration`, then `rails db:migrate`. |
| The web UI answers `403 Forbidden` in production | Declare access control: [Web UI](features/web-ui.md#access-control). |
