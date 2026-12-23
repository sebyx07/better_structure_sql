---
title: SQLite
description: What a SQLite dump contains, virtual tables included.
---

SQLite keeps the statement that created each object. The dump repeats that statement as it is, so everything in it survives: `AUTOINCREMENT`, `WITHOUT ROWID`, `STRICT`, collations, checks and foreign keys.

## What is dumped

| Object | Details |
|---|---|
| Settings of the file | `application_id`, `auto_vacuum` and `user_version`, when they are not zero |
| Tables | The original `CREATE TABLE`, with constraints and foreign keys inside |
| Virtual tables | The original `CREATE VIRTUAL TABLE`, for example with FTS5 |
| Indexes | The original `CREATE INDEX`, partial and expression indexes included |
| Views | The original `CREATE VIEW` |
| Triggers | The original `CREATE TRIGGER` |

Settings of a connection, such as `journal_mode`, are not part of the schema. Rails sets them each time it connects.

## Virtual tables

A full text index is a virtual table that keeps its content in several ordinary tables. The dump contains only the virtual table. SQLite creates the others when it is loaded, and a dump that listed them would fail.

```sql
CREATE VIRTUAL TABLE "notes_search" USING fts5(body, content='notes', content_rowid='id');
```

If the table uses a module from an extension, the connection must load that extension before the dump, and again before the load. `db:schema:doctor` tells you when it is missing.

## Formatting

Tables look the way they were written, since the text is the original. Two databases with the same tables can differ in spaces or quotes if one was built by another tool.

## What is not dumped

Attached databases. Only the main database file is read.

## Loading

The `sqlite3` program is not needed. The whole load runs in one transaction, so an error leaves the tables as they were.
