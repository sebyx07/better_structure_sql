---
title: What is dumped
description: Every object type on every supported database, and what is left out.
---

PostgreSQL is the primary target. MySQL, MariaDB and SQLite are supported and go through the same check in CI: dump, load into an empty database, dump again, compare. The versions tested are in the [CI workflow](https://github.com/sebyx07/better_structure_sql/blob/main/.github/workflows/ci.yml).

## Object types

| Object | [PostgreSQL](/databases/postgresql/) | [MySQL, MariaDB](/databases/mysql/) | [SQLite](/databases/sqlite/) |
|---|---|---|---|
| Tables, columns, defaults, primary keys | Yes | Yes | Yes |
| Generated columns | Yes | Yes | Yes |
| Check and unique constraints | Yes | Yes | Yes |
| Partitioned tables | Yes | Yes | n/a |
| Indexes | Yes | Yes | Yes |
| Foreign keys | Yes | Yes | Yes |
| Views | Yes | Yes | Yes |
| Materialized views | Yes | n/a | n/a |
| Functions and procedures | Yes | Yes | n/a |
| Aggregates | Yes | n/a | n/a |
| Triggers | Yes | Yes | Yes |
| Rewrite rules | Yes | n/a | n/a |
| Row level security | Yes | n/a | n/a |
| Scheduled events | n/a | Yes | n/a |
| Enum types | `CREATE TYPE` | In the column | n/a |
| Composite and range types, domains | Yes | n/a | n/a |
| Collations, text search, extended statistics | Yes | n/a | n/a |
| Sequences | Yes | MariaDB | n/a |
| Extensions | Yes | n/a | n/a |
| Virtual tables | n/a | n/a | Yes |
| Comments | Yes | Yes | n/a |
| Migration versions | Yes | Yes | Yes |

"n/a" means that the database has no such object.

## Never in a dump

- Rows of your tables, and the current values of sequences.
- Users, roles and grants. They belong to the server, not to a schema.
- PostgreSQL schemas other than `public`.
- Anything that can hold a password, such as a foreign server or a subscription.

## Check your own database

```bash
bin/rails db:schema:doctor
```

The [doctor](/tasks/#the-doctor) lists what your database has and a dump does not contain. It also says when a dump would not load without the missing object. The few cases it does not see are on the page [Known limits](https://github.com/sebyx07/better_structure_sql/blob/main/docs/known-limits.md).
