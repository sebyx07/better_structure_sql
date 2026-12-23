---
title: Schema versions
description: Keep a history of the schema in the database, and compare any two points of it.
---

Git knows what the schema should be. A stored version records what a database really had, at the moment of a deploy, where people without database access can read it.

This is optional and off by default.

## Set up

```bash
bin/rails generate better_structure_sql:migration
bin/rails db:migrate
```

```ruby config/initializers/better_structure_sql.rb
BetterStructureSql.configure do |config|
  config.enable_schema_versions = true
  config.schema_versions_limit = 10 # 0 keeps every version
end
```

In a new app, `bin/rails generate better_structure_sql:install --schema-versions` writes the migration and the setting. Then run `bin/rails db:migrate`.

## Store a version at each deploy

```bash
bin/rails db:migrate
bin/rails db:schema:dump_better
bin/rails db:schema:store
```

`db:schema:store` reads the dump on disk. It does not dump by itself, and it does not change the files.

If the content is the same as in the latest version, nothing is stored. Otherwise it adds one row and deletes the oldest rows beyond `schema_versions_limit`. A dump that is a directory is stored as text, with a ZIP of the files next to it.

> [!NOTE]
> Rails skips the dump after `db:migrate` in production by default, which is why the second line is there. The app needs write access to the path.

## See what changed

```bash
bin/rails db:schema:versions
bin/rails db:schema:diff
bin/rails "db:schema:diff[3,5]"
bin/rails "db:schema:diff[5,current]"
bin/rails "db:schema:history[invoices]"
```

`diff` compares the two latest versions, any two, or one with the database as it is now. The output is the one shown in [Drift check in CI](/ci/): object by object, with changes that can lose data marked. `history` lists each version in which one object changed.

The [web UI](/web-ui/) shows the same in a browser.

## Restore

```bash
CONFIRM=1 bin/rails "db:schema:restore[5]"
```

> [!WARNING]
> Restoring empties the database first: every table and every row, including the stored versions. There is no way back. Without `CONFIRM=1` the task says what it would do and stops, and it refuses protected environments such as production.

It is for rebuilding a development or staging database at an earlier point. Download versions you want to keep before you run it.

## From Ruby

```ruby
result = BetterStructureSql::SchemaVersions.store_current
result.stored?    # false when nothing changed
result.version_id

BetterStructureSql::SchemaVersions.latest
BetterStructureSql::SchemaVersions.all_versions
BetterStructureSql::SchemaVersions.find(5).content
```

The table and every method are described in the [repository documentation](https://github.com/sebyx07/better_structure_sql/blob/main/docs/schema_versions.md).
