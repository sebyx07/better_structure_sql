---
title: PostgreSQL
description: What a PostgreSQL dump contains, how it is written, and what it leaves out.
---

The gem reads the system catalogs. Where PostgreSQL has a function that prints a definition, such as `pg_get_viewdef` or `pg_get_indexdef`, the dump uses that text.

## What is dumped

| Object | Details |
|---|---|
| Extensions | With the schema they live in. What an extension creates itself is not repeated |
| Collations | All providers, with custom rules |
| Text search | Dictionaries and configurations |
| Types | Enum, composite and range types, and domains with every check |
| Functions | Functions, procedures and aggregates, overloads included |
| Sequences | With the column that owns them. Never the current value |
| Tables | Identity and generated columns, collations, storage settings, `UNLOGGED`, storage parameters |
| Constraints | Primary key, unique, check, exclusion and named not-null constraints, `NOT VALID` kept |
| Partitions | Written right after their parent, with whatever differs from it |
| Inheritance | Parents first. A child lists only what is its own |
| Indexes | Every access method, partial and expression indexes, indexes of partitions |
| Extended statistics | `CREATE STATISTICS` |
| Table settings | Replica identity, clustering index |
| Foreign keys | Composite keys, actions, `DEFERRABLE`, `MATCH FULL`, `NOT VALID` |
| Views | Options and column defaults |
| Materialized views | With their indexes, storage parameters and statistics |
| Triggers | With their firing mode, such as `ENABLE ALWAYS` |
| Rules | Rewrite rules on tables and views, with their firing mode |
| Row level security | `ENABLE`, `FORCE` and every policy |
| Comments | On all of the above, columns, constraints and domains included. Not on extensions |

An index left invalid by a failed `CREATE INDEX CONCURRENTLY` is skipped: loading it would give other databases a working index that this one does not have.

## Order

Objects are written so that each one finds what it needs. The sections have a fixed order. Types, functions, views and materialized views are sorted by their dependencies in `pg_depend`, tables by name with parents before children.

A function that needs a table comes after the tables, unless a table needs it first, for example in a column default. Then it stands right before that table. If the function needs that same table, the dump creates the table, then the function, and adds the default at the end.

If two objects need each other, no order loads. The dump is still complete, and `db:schema:doctor` names them.

## Row level security

```sql Part of a dump
ALTER TABLE "public"."invoices" ENABLE ROW LEVEL SECURITY;
CREATE POLICY "own_invoices" ON "public"."invoices" FOR SELECT TO "app_user"
  USING ((account_id = (current_setting('app.account_id'::text))::bigint));
```

Policies name roles, and roles belong to the server. Create the roles before you load the dump, otherwise PostgreSQL rejects the policy.

## What is not dumped

- Schemas other than `public`. An extension may live in any schema.
- Foreign data wrappers, foreign servers, foreign tables and user mappings
- Publications, subscriptions and event triggers
- Custom operators, operator classes, casts, languages and base types. An extension usually brings them, and recreates them
- Grants, owners, tablespaces, security labels and `ALTER DATABASE` settings

`db:schema:doctor` lists the ones your database has, except owners. If a dumped object needs one of them, that is reported as an error, because the dump would not load.

## Loading

The loader sends the statements over the ActiveRecord connection, so `psql` is not needed. A failed load leaves nothing behind for up to 500 statements. Longer dumps are committed in parts of that size, because PostgreSQL holds a lock for every object that a transaction creates.
