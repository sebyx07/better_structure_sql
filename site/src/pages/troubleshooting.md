---
title: Troubleshooting
description: Messages you may see, what causes them and what to do.
---

Start with `bin/rails db:schema:doctor`. It checks the database, the files and the settings, and says what to do about each finding.

## Dumping

### Rails still calls pg_dump or mysqldump

`replace_default_dump` is off, or `output_path` ends in `.rb`. Set the first to `true` and the second to a `.sql` file or a directory. Then `db:schema:dump` uses the gem.

### Unsupported database adapter

The gem knows the connection adapters `postgresql`, `postgis`, `mysql2`, `trilogy` and `sqlite3`. For another adapter that talks to one of these databases, set `config.adapter`:

```ruby
BetterStructureSql.configure do |config|
  config.adapter = :postgresql
end
```

### An object is missing

Run the doctor. Usual reasons: the object is outside the `public` schema, an `include_*` option is off, or on MySQL the account may not see it. Each [database page](/databases/) lists what is never dumped. If the object should be there, [open an issue](https://github.com/sebyx07/better_structure_sql/issues) with its definition.

### The dump differs between two machines

First compare the databases, not the files: `bin/rails db:schema:verify` on both. Common causes are migrations that ran in another order, so that columns are in another order, and objects that somebody created by hand. `bin/rails db:migrate:reset` gives you a dump made from the migrations alone.

Two major versions of a server [spell a few things differently](https://github.com/sebyx07/better_structure_sql/blob/main/docs/known-limits.md#between-server-versions), so use the same one everywhere. If the databases and the major version are the same and the files are not, that is a bug. Please report it.

## Loading

### The database has tables of this schema already

A schema loads into an empty database. The loader drops nothing, and tables that exist would stay as they are:

```bash
bin/rails db:drop db:create db:schema:load
```

To update the database you have, run `bin/rails db:migrate` instead.

### A statement fails

The error names the file, the line and the statement. If an object is missing, the doctor tells you whether the dump leaves something out that the statement needs, such as a function in another schema. On PostgreSQL, a policy fails when its role does not exist: create the role first.

### Syntax error near a trigger or function on MySQL

The file was loaded with the `mysql` client. Load it with the gem: set `replace_default_load`, or run `db:schema:load_better`. The reason is on the [MySQL page](/databases/mysql/#loading-a-dump).

### Git reports a conflict in the dump on every merge

Use one file per object, or the merge driver, or both: [Merging branches](/multi-file/#merging-branches).

## Schema versions and web UI

### Schema versioning is not enabled

`db:schema:store`, `db:schema:versions` and `db:schema:cleanup` need `config.enable_schema_versions = true`.

### This database has no schema versions table

Or `Schema versions table does not exist`, from `db:schema:store`. Create it:

```bash
bin/rails generate better_structure_sql:migration
bin/rails db:migrate
```

### The web UI answers 403 Forbidden

Outside development and test, the engine is closed until you say who may enter. The response body shows both ways to do that, and so does [Web UI](/web-ui/#who-may-see-it).
