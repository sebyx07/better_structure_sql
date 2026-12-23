# Known limits

What a dump leaves out on purpose, and the few cases that do not work. `rails db:schema:doctor` names most of what applies to your own database from the first two sections; it does not look for the rest: [Check what a dump leaves out](usage.md#check-what-a-dump-leaves-out).

## Not part of a dump

| What | Why, and what to do |
|---|---|
| PostgreSQL schemas other than `public`, and a partition that lives in one | Not supported |
| Grants and `REVOKE`s, roles, owners, default privileges; `DEFINER` on MySQL | They belong to a server's accounts. Create roles that policies name before the load. Code that runs with the rights of its owner gets those of the account that loads the dump, which can be more than before: on MySQL and MariaDB triggers, events and what is not declared `SQL SECURITY INVOKER`, on PostgreSQL `SECURITY DEFINER` functions and views without `security_invoker`. Load as an account with no more rights than the code needs |
| PostgreSQL: foreign tables, foreign servers, user mappings, publications, subscriptions, event triggers, tablespaces, security labels, `ALTER DATABASE` settings | They belong to a server, and some hold credentials |
| MySQL and MariaDB tables that live on another server: engines `FEDERATED`, `CONNECT`, `SPIDER`, `SPHINX` | Their options and comments can hold the password of that server. Create them in a step of their own, with the views and triggers that use them: those are left out too |
| MySQL and MariaDB views that read a table, column or function that no longer exists | `CREATE VIEW` would stop the load. Repair or drop them |
| The `CONNECTION` option of any other MySQL or MariaDB table | It is left over from a former engine, does nothing, and can hold a password. The comment of a former `SPIDER` table can hold one too, and **is** dumped, because it looks like any other comment: remove it |
| Base types, operators, operator classes and families, casts, conversions, transforms, languages, access methods, text search parsers and templates of your own | No generator. An extension that owns them recreates them |
| Invalid indexes, left behind by a failed `CREATE INDEX CONCURRENTLY` | They do nothing. Drop them |
| Comments on extensions and on the schema `public` | The text of an extension's comment comes with the version installed on the server, so the dump would differ between machines |
| Your own columns, indexes, constraints, statistics, comments, rules and settings such as `REPLICA IDENTITY` on a table of an extension; a comment on your trigger there, and a trigger there that calls a built-in function or one of the extension | PostgreSQL does not record that they are yours. Triggers that call a function of your own are dumped, and so are row level security and policies |
| `DEPENDS ON EXTENSION` of a function, index, trigger or materialized view | Not supported. Without it `DROP EXTENSION` leaves the object in place. Run the `ALTER ... DEPENDS ON EXTENSION` again after a load |
| Your changes to a text search object of PostgreSQL itself or of an extension | Only objects of your own are dumped. Create a copy: `CREATE TEXT SEARCH CONFIGURATION ... (COPY = ...)` |
| What you removed from an extension or changed in it, such as a policy or a function | `CREATE EXTENSION` creates it again as the extension has it |
| The version of an extension | Servers have different ones, and a dump with a version would load only where that one is installed. `pg_dump` leaves it out as well |
| An index of your own on a shadow table of an SQLite virtual table | SQLite does not tell it from the module's own |
| Attached SQLite databases, and temporary tables | Only the main database file is dumped |
| MySQL and MariaDB events that are over and were not created with `ON COMPLETION PRESERVE` | The server drops them itself, or would refuse to create them again |
| MySQL and MariaDB triggers, events and routines that the account may not see | The server hides them without an error. `db:schema:doctor` names the missing privilege, unless the account has a role active |
| Table data, sequence values, `AUTO_INCREMENT` counters | A dump is structure only |

## A dump that does not load

| Case | Why |
|---|---|
| An object in `public` that needs one of another schema: a foreign key, a column type, a function or its argument types | Only `public` is dumped. The doctor reports it as an error. Objects of an extension in another schema work |
| Objects that need each other: `BEGIN ATOMIC` functions calling each other, views turned into a cycle with `CREATE OR REPLACE VIEW` | No order works. The dump logs a warning with the names, the doctor reports an error |
| An SQLite virtual table whose module is not loaded on the connection, and every virtual table on SQLite older than 3.37 | The dump itself stops: it cannot read the table, or cannot tell its shadow tables from yours |

### PostgreSQL

| Case | Why |
|---|---|
| A range type with a `CANONICAL` function; an aggregate whose `SORTOP` is an operator of your own | They need something that is not dumped, or each other |
| An index of a materialized view that uses the view's own row type | The index is written with the view |
| A column default or check that names an index as a constant, `'index_name'::regclass` | Indexes are created after the tables. Tables, views and sequences work |
| A view or a column default that calls `f()`, when an overload whose arguments all have defaults, such as `f(a text DEFAULT 'x')`, was created later | The text of the call is ambiguous now. The existing object still works, because it keeps the function it was created with, but its definition cannot be run again, not from a `pg_dump` dump either |
| An index, a generated column or a later check that calls an SQL function, when that function calls one with a table's row type as argument, and its body is a string | PostgreSQL does not record what a string body calls. Write the body as `BEGIN ATOMIC ... END`, which it does record |
| An inheritance child of several parents, when a column is generated in only one of them | PostgreSQL refuses to create such a child. A `pg_dump` dump does not load either. When a parent generates the column and the child does not, the dump stops and names it |
| A table of your own named like a system catalog of PostgreSQL, such as `pg_user` or `pg_stats`, with a serial key or anything else that needs an `ALTER TABLE` | The statement reaches the system catalog first. PostgreSQL keeps the prefix `pg_` for itself: rename the table |
| A default that is not ASCII on a column of the internal type `"char"`, on PostgreSQL 14 | The dump itself stops: the server stores half a character and returns invalid text |
| Loading as a role that has a schema of its own name, when the dump was made as another role or the schema existed before the load | `"$user"` in the search path is that schema: the tables are created there, and the next dump leaves them out. Set `config.search_path = 'public'`, and `schema_search_path: public` in `config/database.yml`. When an extension lives in a schema named like the dumping role, the dump leaves `"$user"` out itself, so that dump differs from one made by another role |

### MySQL and MariaDB

| Case | Why |
|---|---|
| MySQL: a `CHECK` with a character that is not ASCII in a string, created over a connection with `encoding: latin1` | The server prints the string as `_latin1x'e9'` and cannot read that itself. Create the check again over `utf8mb4` |
| MySQL: an `ENUM` column whose `DEFAULT` has a character of four bytes, such as an emoji | The server prints the value as `?` in the list and correctly in the default, so the two no longer match |
| MySQL: a table in a general `TABLESPACE`. MySQL and MariaDB: one with a `DATA DIRECTORY` | The dump names it, and a server that has no such tablespace or directory refuses the table. Create it there first. The doctor does not report it |

### SQLite

| Case | Why |
|---|---|
| An SQLite table named like a table-valued PRAGMA function, such as `pragma_table_xinfo` | The dump itself stops: SQLite reads the table instead of calling the function |
| An FTS4 table on SQLite with `content="t"`, no columns of its own, and a name before `t` | SQLite needs `t` first. FTS5 works |

## A database that comes back slightly different

### PostgreSQL

| Case | What changes |
|---|---|
| A materialized view whose query fails on empty tables, such as a division by `count(*)` | It is created without rows, and the log names it. `REFRESH` it once its tables have rows, or divide by `nullif(count(*), 0)`. A load with `psql` instead of `rails db:schema:load` stops at it |
| A column, a function call or another array inside an array that is compared with another type, such as `title = ANY (ARRAY[subtitle])` on `varchar` columns | The spelling of the cast, once. The condition is the same |
| A constant cast to a limited interval, such as `'1 day 05:00'::interval::interval day` | The spelling of the constant, once. The value is the same |
| A string constant alone in the `SELECT` list of a `BEGIN ATOMIC` body | It gains `AS text`, once |
| The partitions of a table with two equal `UNIQUE` constraints | Which index of a partition belongs to which of the two can change |
| A view over a function that returns `SETOF` a table which got columns later | The column list in the view, once. The view selects the same |
| `WITH (toast.*)` on a table whose last column that needs a TOAST table was dropped | The option disappears, once. It had no effect any more |
| A column added to or dropped from an `INHERITS` parent after its child was created | The position of the column in the child, as with `pg_dump` |
| An inheritance child that validated a constraint its parent has `NOT VALID`, or that was created after the parent got it | It can come back `NOT VALID`. New rows are checked all the same. Run `ALTER TABLE child VALIDATE CONSTRAINT ...` after the load |
| A foreign key with `ON DELETE SET NULL (column)` that a partition had before it was attached, when that partition is partitioned itself | It can come back with the column list of its parent's key when the column numbers match. It matters only after the partition is detached |
| A partition that a foreign key refers to was detached | PostgreSQL drops that key from the partitions of the referencing table, a bug of the server. The loaded database has it again |
| PostgreSQL 18 and newer: generated `NOT NULL` names of a partition that was attached | They become the names of the parent's |
| PostgreSQL 18 and newer: `SET NOT NULL` on a column of a partition that already inherits `NOT NULL` | The column stays `NOT NULL`, but only as inherited: it loses it when the partitioned table drops its own later. The same with `pg_dump` |

### MySQL and MariaDB

| Case | What changes |
|---|---|
| MySQL: a routine `COMMENT` with other than ASCII characters, created over a latin1 connection | The server itself returns the comment garbled |
| A character of four bytes, such as an emoji, in a value of an `ENUM`; on MariaDB also in a plain column default | The server itself prints it as `?`, and so does the dump. A default that is an expression is not affected |
| Such a character in a comment | The server stored `?` already when the comment was created |
| A routine, trigger or event whose body names its own database, such as `CALL app.next_id()` | Bodies are text and stay as they are: loaded into another database, the code goes on using `app`. The same with `mysqldump`. Leave the database out |
| A view that joins two tables of the same name, one of its own database and one of another | The names of columns lose the database and are ambiguous when the dump is loaded. Give the tables aliases in the view |
| Loading into a server with another default collation | Tables keep theirs. Views, routines, triggers and events that were created under the default of the old server compare text by the default of the new one |
| An event without `STARTS`, or with one in the very second it was created | It counts from the load, so `EVERY 1 WEEK` can run on another weekday. Write a `STARTS` at any other time to fix the day |
| A view that calls a stored function named like a built-in one, `app.abs(id)` | It calls the built-in function: a dump cannot name the database. Rename the function |
| A view with `WITH users AS (...)` that also reads the table, as `app.users` | It reads the `WITH` query both times. Give that query another name |
| MySQL over a connection with `encoding: latin1`: a value that is not ASCII in `PARTITION BY LIST COLUMNS` | It comes back garbled. Dump over `utf8mb4`, the default of Rails. MySQL 8.4 cannot even describe a table with a `CHECK` on a column whose name is not ASCII there: the dump stops |

## Between server versions

The same schema gives the same dump on every machine with the same major version of the server. The exceptions: the spellings above that change once after a load, a default of type `money`, see [Surprises](#surprises), and an extension in a schema named like the dumping role, see [A dump that does not load](#a-dump-that-does-not-load). Between major versions these differ:

| What | Difference |
|---|---|
| Views over one table | PostgreSQL 14 and 15 print `users.id` in the body, 16 and newer print `id`. Both load everywhere |
| Sequences of unlogged tables | Dumped as unlogged on PostgreSQL 15 and newer. That dump needs PostgreSQL 15 to load |
| Old ICU locale names in collations | PostgreSQL 14 keeps them, newer servers rewrite them on load, so the dump changes once |
| A foreign key to columns without a unique key | MySQL 8.4 and newer refuse it by default, so a dump from 8.0 does not load there. A dump from 8.4 switches the check off with a variable that MySQL 8.0 and MariaDB do not know, and does not load on them |
| MySQL and MariaDB | A dump of one is not made for the other. MariaDB refuses a `CHECK` with a quote inside a string, for example, the way MySQL prints it |

Use the same major version in development, CI and production, and none of this shows.

## Surprises

- SQLite stores Rails' query log tags (`config.active_record.query_log_tags_enabled`) inside the text of indexes and views, so they show up in the dump: `/*application='Blog'*/`.
- PostgreSQL: a default of type `money` is printed in the server's own currency format (`lc_monetary`), so it differs between servers with another locale.
- A schema directory with more than 65,534 files cannot be stored as a [schema version](schema_versions.md).
- The web UI and `db:schema:history` read stored versions in the dialect of the database that stores them. Versions of a MySQL schema stored in PostgreSQL are compared as PostgreSQL, which misses changes such as the order of triggers.
- The gem looks for its tables and those of Rails under their usual names. With `config.active_record.table_name_prefix` or `_suffix` set, or another `schema_migrations_table_name`, a dump has that table but not the versions in it, so after a load every migration is pending. With a prefix or suffix, schema versions cannot be stored either: the generated migration creates their table with it.
- Two dumps into one directory at the same time wait for each other, except on Windows: there they can remove each other's files. The next dump repairs that.
- A `COMMIT` in a hand-written PostgreSQL file is obeyed: what comes before it stays when the load fails later.
- A load that fails is undone on SQLite, except for the PRAGMAs the dump starts with, on PostgreSQL per 500 statements, and not at all on MySQL: [When a load fails](usage.md#when-a-load-fails).
- With both `replace_default_*` options off and a directory as `output_path`, `db:test:prepare` and Rails' parallel tests still look for `db/structure.sql`. Turn the options on.

A case that is missing here is a bug: please [report it](https://github.com/sebyx07/better_structure_sql/issues) with the definition of the object.
