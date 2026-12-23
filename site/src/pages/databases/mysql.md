---
title: MySQL and MariaDB
nav: MySQL and MariaDB
description: What a MySQL or MariaDB dump contains, and why it is loaded through the gem.
---

Both the `mysql2` and the `trilogy` driver work. The dump is based on the server's own `SHOW CREATE` output, without the parts that tie it to one server.

## What is dumped

| Object | Details |
|---|---|
| Tables | Column types as the server prints them, `AUTO_INCREMENT`, `ON UPDATE`, generated columns, engine, collation and other table options |
| Partitions | `PARTITION BY` with every partition |
| Constraints | Primary keys and checks, `NOT ENFORCED` kept |
| Indexes | Unique, `FULLTEXT`, `SPATIAL`, prefix lengths, `DESC`, expressions, `INVISIBLE` |
| Foreign keys | Composite keys and actions |
| Views | In the order they need each other, with `CHECK OPTION` |
| Functions and procedures | With the `sql_mode` they were written under. On MariaDB also packages |
| Triggers | In firing order |
| Events | With their time zone |
| Sequences | MariaDB only |
| Comments | On tables, columns, indexes, routines and events, as part of their statement |

```sql Part of a dump
CREATE TABLE IF NOT EXISTS `readings` (
  `id` bigint NOT NULL,
  `taken_on` date NOT NULL,
  PRIMARY KEY (`id`, `taken_on`)
) ENGINE=InnoDB DEFAULT COLLATE=utf8mb4_0900_ai_ci
PARTITION BY RANGE (year(`taken_on`))
(PARTITION p2025 VALUES LESS THAN (2026) ENGINE = InnoDB,
 PARTITION pmax VALUES LESS THAN MAXVALUE ENGINE = InnoDB);
```

## What is changed or left out

- The `DEFINER` of views, routines, triggers and events. That account may not exist where the dump is loaded.
- The name of the database in views and trigger headers, so that the dump loads into a database with any name. A routine, trigger or event that names the database in its body keeps it.
- The current `AUTO_INCREMENT` value, which changes with the data.
- Events that are over and that the server would drop.
- Tables that live on another server (`FEDERATED`, `CONNECT`, `SPIDER`, `SPHINX`), because their options can hold a password, and what uses them.
- Views that read a table, column or function that no longer exists.
- Grants, because accounts belong to the server.

## Loading a dump

Load it with the gem, not with the `mysql` client:

```ruby config/initializers/better_structure_sql.rb
BetterStructureSql.configure do |config|
  config.replace_default_load = true
end
```

Now `db:schema:load`, `db:setup` and `db:test:prepare` work. Without the option, use `db:schema:load_better`.

Rails' own load runs a single file with the `mysql` client. That client splits statements at every semicolon, also inside a trigger body, unless `DELIMITER` lines tell it otherwise. The dump has none, because `DELIMITER` is a command of that client and not SQL. The gem splits the statements itself and sends them one by one.

MySQL commits after each statement that changes the schema. If a load fails, what ran before the error stays, so drop and create the database before you try again.

## Permissions

The server hides triggers, events and routines from an account without the matching privilege, and it does so without an error. A dump made with such an account misses them. `db:schema:doctor` checks for this and names the privilege to grant.
