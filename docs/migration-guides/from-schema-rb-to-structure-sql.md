# From schema.rb to structure.sql

`schema.rb` cannot express functions, triggers, views, domains, policies and most other database objects. A SQL dump can. This guide moves a Rails app from `db/schema.rb` to a dump written by this gem.

## Before you switch

| Check | Why |
|---|---|
| Your development database is fully migrated | The first SQL dump is made from it |
| Your objects are in the [feature table](../../README.md#what-a-dump-contains), and not under [Known limits](../known-limits.md) | A dump leaves some kinds of objects out. Once the gem is installed, `rails db:schema:doctor` names most of what that means for your database |

## Steps

1. Install:

   ```bash
   bundle add better_structure_sql
   rails generate better_structure_sql:install
   rails db:migrate
   ```

   The generated initializer switches Rails to the SQL format, so `db:migrate` writes `db/structure.sql`, also when no migration is pending.

2. Prove that the dump loads, and run your tests:

   ```bash
   rails db:test:prepare
   rails test    # or your test command
   ```

3. Commit the switch:

   ```bash
   git rm db/schema.rb
   git add db/structure.sql config/initializers/better_structure_sql.rb Gemfile Gemfile.lock
   ```

4. Update anything that names `db/schema.rb`: CI cache keys, deploy scripts, onboarding docs.

For a directory instead of a file, set `config.output_path = 'db/schema'` before step 1's `db:migrate`, and commit `db/schema` in step 3: [Multi-file output](../features/multi-file-output.md).

## Keep the last schema.rb as a stored version

Optional, before you switch: after `bundle add` in step 1, and before the generator. [Schema versions](../schema_versions.md) can store a Ruby schema too:

```ruby
# config/initializers/better_structure_sql.rb
BetterStructureSql.configure do |config|
  config.output_path = 'db/schema.rb'
  config.enable_schema_versions = true
end
```

```bash
rails generate better_structure_sql:migration
rails db:migrate         # Rails still writes schema.rb
rails db:schema:store    # stored with format_type = 'rb'
```

Then delete this initializer, because the generator of step 1 keeps one that exists, and go on with step 1, with `rails generate better_structure_sql:install --schema-versions`. It keeps the migration you have.

## Going back

```ruby
config.replace_default_dump = false
config.replace_default_load = false
```

Remove `config.active_record.schema_format = :sql` from `config/application.rb` if you set it there, run `rails db:schema:dump`, commit `db/schema.rb` and delete `db/structure.sql`. `schema.rb` lacks what it cannot express, such as functions and triggers. Stored versions of either format stay in the table.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `The database has tables of this schema already` | A schema loads into an empty database, unlike `schema.rb`, which replaces each table: run `db:drop db:create` first. |
| An object is missing from the dump | Run `rails db:schema:doctor`. If it should be there, open a bug report with the object's definition. |
| `rails db:schema:dump` still writes `schema.rb` | `replace_default_dump` is off, for example because the generator kept an initializer that existed, or `output_path` ends in `.rb`, which switches the option off. |
| The dump is too large to review | [Large schemas and merge conflicts](../guides/large-schemas.md) |
