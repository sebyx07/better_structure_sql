# What is dumped

PostgreSQL is the primary target. MySQL, MariaDB and SQLite are supported and held to the same test.

The test: create an object, dump, load into an empty database, dump again. Both dumps must be byte-identical, and both databases must describe their objects the same way. The fixtures are in [`spec/fixtures/`](../../spec/fixtures), the servers and drivers tested in [`ci.yml`](../../.github/workflows/ci.yml).

| Object | PostgreSQL | MySQL, MariaDB | SQLite |
|---|---|---|---|
| Tables, columns, constraints, indexes, foreign keys | Yes | Yes | Yes |
| Generated columns | Yes | Yes | Yes |
| Views, triggers | Yes | Yes | Yes |
| Partitions | Yes | Yes | - |
| Functions, procedures | Yes, and aggregates | Yes | - |
| Comments | Yes | Yes | - |
| Sequences | Yes | MariaDB | - |
| Extensions, domains, enum and other types, materialized views | Yes | - | - |
| Row level security, rules, collations, text search, extended statistics | Yes | - | - |
| Scheduled events | - | Yes | - |
| Virtual tables, such as FTS5 and R-Tree | - | - | Yes |
| Applied migrations | Yes | Yes | Yes |

A dash means that the database has no such object, or keeps it inside the table. Rows of your tables, grants and roles are never dumped, and of the PostgreSQL schemas only `public`: [Known limits](../known-limits.md).

To see what a dump of *your* database would miss, run [`rails db:schema:doctor`](../usage.md#check-what-a-dump-leaves-out). A catalog query that fails stops the dump; its objects never go missing in silence.

## PostgreSQL

Definitions come from the server's own functions (`pg_get_viewdef`, `pg_get_indexdef`, `pg_get_constraintdef`, `format_type`, ...). The dump runs in one read-only transaction with fixed session settings, so the settings of your session do not change it.

| Object | Dumped |
|---|---|
| Extensions | `CREATE EXTENSION IF NOT EXISTS`, with the schema of one that lives outside `public`. What an extension owns is not dumped: `CREATE EXTENSION` recreates it |
| Collations | Provider, locale, `DETERMINISTIC`, rules |
| Text search | Dictionaries and configurations with their mappings |
| Enum, composite, range types | With attribute collations and range options |
| Domains | Collation, default, `NOT NULL`, every check |
| Functions, procedures | As `pg_get_functiondef` writes them, SQL-standard bodies included |
| Aggregates | Ordinary, ordered-set, hypothetical-set and moving ones, with their parallel options |
| Sequences | Type, start, increment, limits, `CACHE`, `CYCLE`, `OWNED BY`. Never the current value. The one of an auto-increment key is usually [part of its table](#auto-increment-keys) |
| Tables | Columns with collation, default, identity and generated columns; primary, unique, check and exclusion constraints with `INCLUDE`, `DEFERRABLE` and storage parameters; `NOT VALID`; `UNLOGGED`; storage parameters |
| Table settings | Column storage, compression, statistics target and options; `CLUSTER ON`; `REPLICA IDENTITY` |
| Inheritance | `INHERITS`, with the child's own columns and overrides |
| Partitions | Every level, written with their parent; what differs from the parent (defaults, constraints, indexes, settings) is kept |
| Indexes | Full definition; names and settings of partition indexes; extended statistics (`CREATE STATISTICS`) |
| Foreign keys | Composite, `MATCH FULL`, actions, `DEFERRABLE`, `NOT VALID`, and those of single partitions |
| Views | Options, column defaults, column names; in dependency order together with materialized views and the functions that need them |
| Materialized views | Settings and indexes. Created `WITH DATA` by the load |
| Triggers | Columns, conditions, transition tables, constraint triggers, on views and partitions; firing mode (`ENABLE ALWAYS`, `ENABLE REPLICA`, `DISABLE`) |
| Rules | Rewrite rules on tables and views, with their firing mode |
| Row level security | `ENABLE` and `FORCE ROW LEVEL SECURITY`, policies |
| Comments | On every object above except extensions: [why](../known-limits.md#not-part-of-a-dump) |

Identifiers are double-quoted where the gem writes them. Type names use the short forms: `varchar`, `timestamp(6)`, `timestamptz`.

### Auto-increment keys

A key is written as `bigserial`, `serial` or `smallserial` when its sequence is exactly the one PostgreSQL creates for it. `CREATE SEQUENCE`, `DEFAULT nextval(...)` and `OWNED BY` stay in the dump when anything is different:

- the sequence has another name, also after `ALTER TABLE ... RENAME` in plain SQL. `rename_table` of Rails renames the sequence too
- it has another start, increment, limit, cache or type than PostgreSQL gives it, or `CYCLE`
- the column does not own it, or allows `NULL`
- the table needs something that uses the sequence: a default calling a function that reads it, a column with the row type of a view on it, or two tables that use each other's sequences
- the key belongs to a partition that was attached with a sequence of its own: the partitioned table can use that sequence, and comes first

Anything else that uses the sequence, such as a view or the default of another table, is created after the table with the key.

### Row level security and roles

A policy names roles, and a dump does not create them. A missing role stops the load with `role "app_user" does not exist`. Create the roles first in every environment, CI included:

```sql
CREATE ROLE app_user NOLOGIN;
```

### Spelling

PostgreSQL prints some expressions differently after they were loaded from a dump: `status IN ('a', 'b')` on a `varchar` column, `x BETWEEN 1 AND 2 AND y`, a negative constant. The meaning is the same, but the next dump would differ. The gem writes the second spelling of these, for example `(status)::text = ANY (ARRAY[('a'::character varying)::text, ...])`, so a dump does not change after a reload. Everything else stays as the server prints it. The few spellings that still change once are on [Known limits](../known-limits.md#a-database-that-comes-back-slightly-different).

## MySQL and MariaDB

Object lists come from `information_schema`, definitions from `SHOW CREATE`.

| Object | Dumped |
|---|---|
| Tables | As the server describes them: engine, collation, row format and the other table options; `AUTO_INCREMENT` columns without the counter |
| Columns | The server's type (`int unsigned`, `datetime(6)`, `enum(...)`), defaults, `ON UPDATE`, generated and `INVISIBLE` columns, `SRID`, comments |
| Partitions | `PARTITION BY` and `SUBPARTITION BY` with every partition |
| Check constraints | With `NOT ENFORCED`, on servers that have them |
| Indexes | `UNIQUE`, `FULLTEXT`, `SPATIAL`, prefix lengths, `DESC`, functional key parts, `INVISIBLE` |
| Indexes, foreign keys | Inside `CREATE TABLE`, as `SHOW CREATE TABLE` writes them. The dump starts with `SET foreign_key_checks = 0`, so a table can come before the one its key refers to |
| Views | Algorithm, `SQL SECURITY`, column lists, `CHECK OPTION`; in dependency order; without the database name. Also the materialized and JSON duality views of recent MySQL releases |
| Procedures, functions | With their characteristics, and the `sql_mode` and collation their body was written under |
| Triggers | In firing order |
| Events | Schedule, time zone, status, comment. An event that is over leaves the dump, or stays in it as `DISABLE` when it was created with `ON COMPLETION PRESERVE` |
| Comments | On tables, columns, indexes, routines, events, as part of their statement |
| MariaDB | System-versioned tables, sequences, packages |

`DEFINER` is left out, so an object belongs to the account that loads the dump.

The server hides triggers, events and routines from an account without the privilege to see them, and reports no error. `db:schema:doctor` warns about that, unless the account has a role active: the server does not tell what comes from a role. An account that may run a routine of another account but not read it makes the dump stop; the doctor names the routine and the privilege that is missing.

Routines, triggers and events that were created under another `sql_mode` than a Rails connection has on a server with default settings stand between two `SET` statements that restore it. The same goes for code, views included, that was created under another `collation_connection` than most of the code in the database. The same text can mean something else without these settings. A table with a fixed `TIMESTAMP` default gets such a pair for `time_zone`; on MySQL, one with a zero date as default gets a pair for `sql_mode`.

### Loading a MySQL dump

Load through the gem: `config.replace_default_load = true`, which the install generator sets, or `rails db:schema:load_better`.

Rails' own load of a single file goes through the `mysql` client, which needs `DELIMITER` lines around routine and trigger bodies. The dump has none. The gem splits the statements itself and sends them one by one, under a fixed `sql_mode` and as `utf8mb4`, whatever the connection uses. The connection has its own settings back afterwards, also when a statement fails. MySQL commits after every statement, so a load that fails is not undone: drop and create the database, then load again.

## SQLite

SQLite keeps the text of every `CREATE` statement, and the dump writes that text.

| Object | Dumped |
|---|---|
| Tables | The original statement: `AUTOINCREMENT`, `WITHOUT ROWID`, `STRICT`, collations, generated columns, constraints, foreign keys |
| Virtual tables | `CREATE VIRTUAL TABLE` (FTS5, R-Tree, ...). The shadow tables behind them are left out: the virtual table recreates them |
| Indexes, views, triggers | The original statement. Views by name: SQLite looks up what a view reads only when the view is used. Triggers of the same table, timing and event in the order they were created in, which decides the order they fire in |
| PRAGMAs | `application_id`, `auto_vacuum` and `user_version`, when not zero: the settings stored in the file |

The layout and quoting are those of whoever wrote the statement. There is no foreign key section, because the keys are part of each table. A virtual table stops the dump when its module is not loaded on the connection, or when SQLite is older than 3.37, which cannot tell shadow tables apart.
