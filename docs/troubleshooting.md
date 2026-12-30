# Troubleshooting

Start with `rails db:schema:doctor`. It checks the database, the files and the settings, and says what to do about each finding.

## Dumping

### Rails still calls pg_dump or mysqldump, or writes schema.rb

`replace_default_dump` is off, or `output_path` ends in `.rb`. The first happens when the generator found an initializer and kept it.

### Unsupported database adapter

The gem knows the connection adapters `postgresql`, `postgis`, `mysql2`, `trilogy` and `sqlite3`. For another one that talks to one of these databases, set `config.adapter`, for example to `:postgresql`.

### Error loading the 'postgresql' Active Record adapter

```
Missing a gem it depends on? pg is not part of the bundle. Add it to your Gemfile.
```

`bundle add pg`, or `mysql2`, `trilogy` or `sqlite3` when the message names that one. This gem does not bring a database driver.

### An object is missing

The doctor names most of what a dump leaves out, and why. The rest is on [Known limits](known-limits.md#not-part-of-a-dump). If the object should be there, [open an issue](https://github.com/sebyx07/better_structure_sql/issues) with its definition.

### The dump differs between two machines

First compare the databases, not the files: run `rails db:schema:verify` on both. Usual causes:

- Migrations ran in another order, so columns are in another order. A dump of a database [migrated from scratch](guides/drift-check.md#github-actions) settles it.
- Somebody created an object by hand.
- The servers have another major version, and [spell a few things differently](known-limits.md#between-server-versions). Use the same one everywhere.

If none of this applies, it is a bug. Please report it with the two versions of the statement.

## Loading

### The database has tables of this schema already

A schema loads into an empty database, unlike `schema.rb`, which replaces each table:

```bash
rails db:drop db:create db:schema:load
```

In an application with several databases that drops all of them. Name the one you mean, as the error message does: `rails db:drop:<name> db:create:<name> db:schema:load:<name>`.

In development, `rails db:schema:load` also loads the test database. When that is the one with tables, the message names it, and its commands start with `RAILS_ENV=test`.

To update the database you have, run `rails db:migrate` instead.

### A statement fails

The error names the file, the line and the statement. When an object is missing, the doctor tells whether the dump leaves something out that the statement needs, such as a function in another schema. A policy on PostgreSQL fails when its role does not exist: [create the role first](features/multi-database.md#row-level-security-and-roles). What a failed load leaves behind: [When a load fails](usage.md#when-a-load-fails).

### The table is created here and in another place, with other contents

Two files of one directory, or one file, have a `CREATE TABLE` for the same table, usually because a merge conflict was resolved by hand. The server would keep the first one and skip the second without an error, so nothing is loaded. Let your database [write the dump again](guides/large-schemas.md#resolve-it).

### Syntax error near a trigger or function on MySQL

The file was loaded with the `mysql` client. [Load it through the gem](features/multi-database.md#loading-a-mysql-dump).

### Git reports a conflict in the dump on every merge

It usually does so when both branches have a migration, [on purpose](guides/large-schemas.md#what-the-conflict-is-for). [Resolve it](guides/large-schemas.md#resolve-it) with a new dump, or let the [merge driver](guides/large-schemas.md#the-merge-driver-for-a-single-file) merge a single file.

## Schema versions and web UI

### Schema versioning is not enabled

`db:schema:store`, `db:schema:versions` and `db:schema:cleanup` need `config.enable_schema_versions = true`.

### Schema versions table does not exist

Or `This database has no schema versions table`:

```bash
rails generate better_structure_sql:migration
rails db:migrate
```

### No schema found, from db:schema:store

The task stores what is on disk. Run `rails db:schema:dump_better` first.

### A schema version could not be tried out in a temporary database first

On PostgreSQL and SQLite, `db:schema:restore` loads a version into a temporary database before it drops yours. Here it did not, and the restore [went on without the trial](schema_versions.md#restoring). The line says why:

- "it has CREATE ROLE, which reaches out of its database": such a statement would change more than the temporary database, or, like `current_database()` and `shop.public.orders`, only works in the real one. Nothing to do.
- An error of the server: `pg_hba.conf`, or a pooler in front of it, has a rule for your database only, or wants another password for the others. Let the role reach others too, or restore over a connection that can.

### The web UI answers 403 Forbidden

Outside development and test it is closed until you say [who may enter](features/web-ui.md#access-control).
