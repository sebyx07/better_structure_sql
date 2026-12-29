# Known limits

What a dump leaves out on purpose, and the few cases that do not work. For your own database, [`rails db:schema:doctor`](usage.md#check-what-a-dump-leaves-out) names most of what the first two sections list. It does not look for the rest.

## Not part of a dump

| What | Why, and what to do |
|---|---|
| PostgreSQL schemas other than `public`, and a partition that lives in one | Not supported |
| Grants and `REVOKE`s, roles, owners, default privileges; `DEFINER` on MySQL | They belong to a server's accounts. Create roles that policies name before the load. Code that runs with the rights of its owner gets those of the account that loads the dump, which can be more than before: on MySQL and MariaDB triggers, events and what is not declared `SQL SECURITY INVOKER`, on PostgreSQL `SECURITY DEFINER` functions and views without `security_invoker`. Load as an account with no more rights than the code needs |
| PostgreSQL: foreign tables, foreign servers, user mappings, publications, subscriptions, event triggers, tablespaces, security labels, `ALTER DATABASE` settings | They belong to a server, and some hold credentials |
| MySQL and MariaDB tables that live on another server: engines `FEDERATED`, `CONNECT`, `SPIDER`, `SPHINX` | Their options and comments can hold the password of that server. Create them in a step of their own, with the views and triggers that use them: those are left out too |
| MySQL and MariaDB views that read a table, column or function that no longer exists, and the views that read those | `CREATE VIEW` would stop the load. Repair or drop them |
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
| MySQL 9.2 and newer: JavaScript libraries (`CREATE LIBRARY`) | Not supported. The doctor names them. A routine that imports one stops the load; JavaScript routines without a library work |
| MySQL and MariaDB events that are over and were not created with `ON COMPLETION PRESERVE` | The server drops them itself, or would refuse to create them again |
| MySQL and MariaDB triggers, events and routines that the account may not see | The server hides them without an error. `db:schema:doctor` names the missing privilege, unless the account has a role active |
| Table data, sequence values, `AUTO_INCREMENT` counters | A dump is structure only |

## A dump that does not load

| Case | Why |
|---|---|
| An object in `public` that needs one of another schema: a foreign key, a column type, a function or its argument types | Only `public` is dumped. The doctor reports it as an error. Objects of an extension in another schema work |
| Objects that need each other: `BEGIN ATOMIC` functions calling each other, views turned into a cycle with `CREATE OR REPLACE VIEW` | No order works. The dump logs a warning with the names, the doctor reports an error |
| An SQLite virtual table whose module is not loaded on the connection, and every virtual table on SQLite older than 3.37 | The dump itself stops: it cannot read the table, or cannot tell its shadow tables from yours |

### PostgreSQL dumps

| Case | Why |
|---|---|
| A range type with a `CANONICAL` function; an aggregate whose `SORTOP` is an operator of your own | They need something that is not dumped, or each other |
| A column default or check that names an index as a constant, `'index_name'::regclass` | Indexes are created after the tables. Tables, views and sequences work |
| A view or a column default that calls `f()`, when an overload whose arguments all have defaults, such as `f(a text DEFAULT 'x')`, was created later | The text of the call is ambiguous now. The existing object still works, because it keeps the function it was created with, but its definition cannot be run again, not from a `pg_dump` dump either |
| An index, a generated column or a later check that calls an SQL function, when that function calls one with a table's row type as argument, and its body is a string | PostgreSQL does not record what a string body calls. Write the body as `BEGIN ATOMIC ... END`, which it does record |
| The sequence of a [serial key](features/multi-database.md#auto-increment-keys), named in the string body of a function that a generated column, a partition key or an `EXCLUDE` constraint calls, in a constant such as `'{orders_id_seq}'::regclass[]`, or in a partition bound | PostgreSQL does not record these uses, so the table can come before the one that creates the sequence. Write the body as `BEGIN ATOMIC ... END` and the constant as `ARRAY['orders_id_seq'::regclass]`. For a bound, give the sequence another name: it then has a statement in front of all tables |
| PostgreSQL 16 and older: a partitioned table that uses the sequence of an identity column of its own partition | The sequence is created with the partition, after its parent |
| An inheritance child of several parents, when a column is generated in only one of them | PostgreSQL refuses to create such a child. A `pg_dump` dump does not load either. When a parent generates the column and the child does not, the dump stops, and the error names the table and the column |
| A domain with a `CHECK` whose function reads a table that has a column of an array of that domain | The server refuses to add the check once the table exists (`cannot alter type`), in a `pg_dump` dump too. Drop the check and add it again as `NOT VALID`, or give the function a string body (`AS $$ ... $$`) instead of `BEGIN ATOMIC`. New values are checked all the same |
| A table of your own named like a system catalog of PostgreSQL, such as `pg_user` or `pg_stats`, with anything that needs an `ALTER TABLE`, such as a foreign key | The statement reaches the system catalog first. PostgreSQL keeps the prefix `pg_` for itself: rename the table |
| A default that is not ASCII on a column of the internal type `"char"`, on PostgreSQL 14 | The dump itself stops, and the error names the table and the column: the server stores half a character and returns invalid text |
| Loading as a role that has a schema of its own name, when the dump was made as another role or the schema existed before the load | `"$user"` in the search path is that schema: the tables are created there, and the next dump leaves them out. Set `config.search_path = 'public'`, and `schema_search_path: public` in `config/database.yml`. When an extension lives in a schema named like the dumping role, the dump leaves `"$user"` out itself, so that dump differs from one made by another role |

### MySQL and MariaDB dumps

The load stops at the statement. The doctor does not report these cases.

| Case | Why |
|---|---|
| A trigger that names a column its table no longer has | The server checks it when it is created. Repair or drop it |
| MySQL: a foreign key on a text column whose two tables have different character sets, after only one of them was converted with `foreign_key_checks` off | The server does not create such a key. Convert the other table too |
| A default that is an impossible date, such as `'2020-02-31'`, created with `ALLOW_INVALID_DATES` | The server refuses it without that mode |
| MySQL: a `MERGE` table whose underlying table is gone | The dump itself stops, with the error of the server |
| MySQL 8.0 and 8.4: a view with `CAST(... AT TIME ZONE ...)`; MySQL 8.0: one with `CAST(... AS YEAR)`; MariaDB 11.8 and newer: one with a `UNION` in a derived table that has a list of columns and an `ORDER BY` a column name. `ORDER BY 1` works | The server prints the view in a form it cannot read itself |
| MariaDB: a foreign key that does not fit the table it refers to, such as one to a column without an index | The server accepts it only when the table with the key comes first by name, and the load [warns](usage.md#when-a-load-fails). Otherwise it refuses the table. Repair or drop the key |
| MariaDB: a generated column that needs a special `sql_mode`, such as `NO_UNSIGNED_SUBTRACTION` | The dump is loaded without that mode |
| MariaDB: a system-versioned table with several `HISTORY` partitions, but neither `INTERVAL` nor `LIMIT` | The server does not create such a table in one statement |
| MySQL: an `ENUM` column whose `DEFAULT` has a character of four bytes, such as an emoji | The server prints the value as `?` in the list and correctly in the default, so the two no longer match |
| MySQL: a table in a general `TABLESPACE`. MySQL and MariaDB: one with a `DATA DIRECTORY` | The dump names it, and a server that has no such tablespace or directory refuses the table. Create it there first |

### SQLite dumps

| Case | Why |
|---|---|
| An SQLite table named like a table-valued PRAGMA function, such as `pragma_table_xinfo` | The dump itself stops: SQLite reads the table instead of calling the function |
| An FTS4 table on SQLite with `content="t"`, no columns of its own, and a name before `t` | SQLite needs `t` first. FTS5 works |

## A database that comes back slightly different

### PostgreSQL databases

| Case | What changes |
|---|---|
| A materialized view whose query fails on empty tables, such as a division by `count(*)` | It is created without rows, and the log names it. `REFRESH` it once its tables have rows, or divide by `nullif(count(*), 0)`. A load with `psql` instead of `rails db:schema:load` stops at it |
| A column, a function call or another array inside an array that is compared with another type, such as `title = ANY (ARRAY[subtitle])` on `varchar` columns | The spelling of the cast, once. The condition is the same |
| A constant cast to a limited interval, such as `'1 day 05:00'::interval::interval day` | The spelling of the constant, once. The value is the same |
| A string constant alone in the `SELECT` list of a `BEGIN ATOMIC` body | It gains `AS text`, once |
| The partitions of a table with two equal `UNIQUE` constraints | Which index of a partition belongs to which of the two can change |
| A view over a function that returns `SETOF` a table which got columns later | The column list in the view, once. The view selects the same |
| `WITH (toast.*)` on a table whose last column that needs a TOAST table was dropped | The option disappears, once. It had no effect any more |
| A column added to or dropped from an `INHERITS` parent after its child was created, or a table that got its parent with `ALTER TABLE ... INHERIT` | The position of the column in the child, as with `pg_dump` |
| A key added with `ALTER TABLE ONLY` to a partitioned table that has partitions | All partitions have it after the load |
| An inheritance child that validated a constraint its parent has `NOT VALID`, or that was created after the parent got it | It can come back `NOT VALID`. New rows are checked all the same. Run `ALTER TABLE child VALIDATE CONSTRAINT ...` after the load |
| A foreign key with `ON DELETE SET NULL (column)` that a partition had before it was attached, when that partition is partitioned itself | It can come back with the column list of its parent's key when the column numbers match. It matters only after the partition is detached |
| A column under a primary or unique key of a partitioned table was renamed | The generated name of that key on the partitions, such as `events_2020_id_kind_key`, has the new name of the column |
| A partition that a foreign key refers to was detached | PostgreSQL drops that key from the partitions of the referencing table, a bug of the server. The loaded database has it again |
| PostgreSQL 18 and newer: the generated name of a `NOT NULL` on a partition that was attached, and the chosen name of one that is `NOT VALID` | It becomes the name that the parent's has |
| PostgreSQL 18 and newer: `SET NOT NULL` on a column of a partition that already inherits `NOT NULL` | The column stays `NOT NULL`, but only as inherited: it loses it when the partitioned table drops its own later. The same with `pg_dump` |

### MySQL and MariaDB databases

| Case | What changes |
|---|---|
| A character of four bytes, such as an emoji, in a value of an `ENUM`; on MariaDB also in a plain column default | The server itself prints it as `?`, and so does the dump. A default that is an expression is not affected |
| Such a character in a comment | The server stored `?` already when the comment was created |
| A routine, trigger or event whose body names its own database, such as `CALL app.next_id()` | Bodies are text and stay as they are: loaded into another database, the code goes on using `app`. The same with `mysqldump`. Leave the database out |
| A view that joins two tables of the same name, one of its own database and one of another | The names of columns lose the database and are ambiguous when the dump is loaded. Give the tables aliases in the view |
| A dump from a server with `lower_case_table_names=1`, the default on Windows, loaded into one that tells upper and lower case apart, the default on Linux | The server stores table names in lower case, and the dump has them that way. Routines, triggers and events keep the spelling of their author: code that says `Users` does not find the table `users`. On MariaDB the load stops at a trigger whose `ON` has another spelling. Write table names in lower case in stored code |
| Loading into a server with another default collation | Tables keep theirs. Views, routines, triggers and events that were created under the default of the old server compare text by the default of the new one |
| MySQL: a column that allows `NULL` and whose default was removed with `ALTER TABLE ... ALTER COLUMN ... DROP DEFAULT` | An insert without a value for it failed, and stores `NULL` after a load: `CREATE TABLE` always gives such a column `DEFAULT NULL`. Run the `ALTER TABLE` again after the load. `change_column_default` of Rails does not create such a column |
| An event without `STARTS`, or with one in the very second it was created | It counts from the load, so `EVERY 1 WEEK` can run on another weekday. Write a `STARTS` at any other time to fix the day |
| MariaDB: a `CHECK` or a generated column that compares a `TIMESTAMP` with a constant | Recent releases take the constant for a time in the zone of the session that opened the table first. Dump with the time zone the application uses |
| A view that calls a stored function named like a built-in one, `app.abs(id)` | It calls the built-in function: a dump cannot name the database. Rename the function |
| A view with `WITH users AS (...)` that also reads the table, as `app.users` | It reads the `WITH` query both times. Give that query another name |

## Between server versions

The same schema gives the same dump on every machine with the same major version of the server. The exceptions: the spellings above that change once after a load, a default of type `money`, see [Surprises](#surprises), and an extension in a schema named like the dumping role, see [A dump that does not load](#a-dump-that-does-not-load). Between major versions these differ:

| What | Difference |
|---|---|
| Views over one table | PostgreSQL 14 and 15 print `users.id` in the body, 16 and newer print `id`. Both load everywhere |
| Sequences of unlogged tables | Dumped as unlogged on PostgreSQL 15 and newer, when they are not [part of their table](features/multi-database.md#auto-increment-keys). That dump needs PostgreSQL 15 to load |
| Old ICU locale names in collations | PostgreSQL 14 keeps them, newer servers rewrite them on load, so the dump changes once |
| A foreign key to columns without a unique key, or one whose columns refer to themselves | MySQL 8.4 and newer refuse it by default, so a dump from 8.0 does not load there. A dump from 8.4 with such a key starts with `SET restrict_fk_on_non_standard_key = OFF;`. MySQL 8.0 and MariaDB do not know that variable, so it does not load on them |
| MySQL and MariaDB | A dump of one is not made for the other. MariaDB refuses a `CHECK` with a quote inside a string, for example, the way MySQL prints it |

Use the same major version in development, CI and production, and none of this shows.

## Surprises

- SQLite, MySQL and MariaDB store the comment of Rails' query log tags with some objects, such as `/*application='Blog'*/`. A dump leaves it out. It stays when a tag is neither one of Rails' nor in `config.active_record.query_log_tags` of the environment that dumps. A comment of your own at the end of a statement is removed too when it has exactly this form: `/*application:Blog*/` goes, `/* application: Blog */` and `/*owner:billing*/` stay.
- Tables named in `ActiveRecord::SchemaDumper.ignore_tables` are dumped. Rails' own structure dump leaves them out. There is no option for it.
- PostgreSQL: a default of type `money` is printed in the server's own currency format (`lc_monetary`), so it differs between servers with another locale.
- SQLite reads its whole list of objects after each `CREATE`, so twice the tables take about four times as long to load: 500 tables under a second of CPU time, 3,000 about 40 seconds.
- A schema directory with more than 65,534 files cannot be stored as a [schema version](schema_versions.md).
- The web UI and `db:schema:history` read stored versions in the dialect of the database that stores them. Versions of a MySQL schema stored in PostgreSQL are compared as PostgreSQL, which misses changes such as the order of triggers.
- The gem looks for its tables and those of Rails under their usual names. With `config.active_record.table_name_prefix` or `_suffix` set, or another `schema_migrations_table_name`, a dump has that table but not the versions in it, so after a load every migration is pending. With a prefix or suffix, schema versions cannot be stored either: the generated migration creates their table with it.
- Two dumps into one directory at the same time wait for each other, except on Windows: there they can remove each other's files. The next dump repairs that.
- A `COMMIT` in a hand-written PostgreSQL file is obeyed: what comes before it stays when the load fails later.
- A load that fails is undone on SQLite, except for the PRAGMAs the dump starts with, on PostgreSQL per 500 statements, and not at all on MySQL: [When a load fails](usage.md#when-a-load-fails).
- With both `replace_default_*` options off and a directory as `output_path`, `db:test:prepare` and Rails' parallel tests still look for `db/structure.sql`. Turn the options on.

A case that is missing here is a bug: please [report it](https://github.com/sebyx07/better_structure_sql/issues) with the definition of the object.
