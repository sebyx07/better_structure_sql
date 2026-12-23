---
title: Compared with pg_dump and schema.rb
nav: Compare
description: What changes when you switch, and when you should not.
---

## At a glance

| | `schema.rb` | Rails with `pg_dump` | BetterStructureSql |
|---|---|---|---|
| Format | Ruby | SQL | SQL |
| Written by | Rails | The database's client program | Ruby, over the ActiveRecord connection |
| Client program needed | No | Yes, wherever a dump is written or loaded | No |
| Functions, triggers, views | No, not without another gem | Yes | Yes |
| Same bytes whoever dumps | Yes | Only with the same client version | Yes, on the same major version of the server |
| Files | One | One | One, or a directory |
| Other PostgreSQL schemas | Partly | Yes | No, only `public` |
| Data | No | No, but `pg_dump` itself can | No |

## Where the noise comes from

Rails calls `pg_dump`, removes the header comments and saves the rest. What is left still depends on the client. A newer `pg_dump` adds settings that an older one does not know, for example `SET transaction_timeout = 0;`. Everyone whose client differs commits that line in or out, and a server that does not know the setting stops with an error when it loads the file.

The gem writes a fixed header, no version comments, and every list in a defined order. It asks the server for definitions where PostgreSQL has a function for it (`pg_get_viewdef`, `pg_get_indexdef` and others), so the SQL is the server's own. That is why two major versions of a server can [spell a few things differently](https://github.com/sebyx07/better_structure_sql/blob/main/docs/known-limits.md#between-server-versions). Use the same one everywhere.

This is checked, not promised: CI dumps a schema, loads it into an empty database, dumps again, and fails unless the two files are byte-identical. It does so on every server version in the [CI workflow](https://github.com/sebyx07/better_structure_sql/blob/main/.github/workflows/ci.yml).

## When to stay with what you have

- **Your schema is tables, indexes and foreign keys.** `schema.rb` covers that well and needs no gem.
- **You use PostgreSQL schemas other than `public`.** The gem does not dump them. Keep `pg_dump`.
- **You depend on objects the gem leaves out**, such as foreign data wrappers, custom operators or grants. Each [database page](/databases/) lists them, and `db:schema:doctor` checks your own database.
- **You need a backup.** This is a schema dump. It never contains your rows, apart from the version list in `schema_migrations`.
- **Your structure.sql never causes trouble.** If everyone runs the same client and the file is short, you gain little.

## What stays the same

The dump is plain SQL in `db/structure.sql`. Rails' tasks keep their names, `schema_migrations` is filled in as before, and `maintain_test_schema!` works. If you remove the gem, set `schema_format = :sql` in `config/application.rb`, which the gem did for you, and Rails writes the file with `pg_dump` again.

> [!NOTE]
> On MySQL and MariaDB, load the file through the gem. Rails' own load runs it with the `mysql` client, which needs `DELIMITER` lines that the dump does not have. See [MySQL and MariaDB](/databases/mysql/#loading-a-dump).
