# Schema versions

Git knows what the schema should be. A stored version records what a database really had at the moment of a deploy, where people without access to production can read it. Optional, off by default.

## Setup

```ruby
# config/initializers/better_structure_sql.rb
BetterStructureSql.configure do |config|
  config.enable_schema_versions = true
  config.schema_versions_limit = 10   # 0 keeps every version
end
```

The versions need a table. In a new installation `rails generate better_structure_sql:install --schema-versions` does both steps; otherwise:

```bash
rails generate better_structure_sql:migration
rails db:migrate
```

## Table

`better_structure_sql_schema_versions`, created by [`migration.rb.erb`](../lib/generators/better_structure_sql/templates/migration.rb.erb):

| Column | Type | Holds |
|---|---|---|
| `content` | text, not null | The schema text. Multi-file: every file concatenated in load order |
| `content_hash` | string(32), not null | MD5 hex digest of `content` |
| `zip_archive` | binary, null | Multi-file only: ZIP of the directory |
| `pg_version` | string, not null | Database server version. The name is historical: it holds the MySQL or SQLite version on those databases |
| `format_type` | string, not null | `sql` or `rb` |
| `output_mode` | string, not null | `single_file` or `multi_file` |
| `content_size` | bigint, not null | Bytes |
| `line_count` | integer, not null | Lines |
| `file_count` | integer, null | Multi-file only: number of `.sql` files |
| `created_at` | timestamp, not null | |

Indexes on `created_at`, `content_hash` and `output_mode`; check constraints on `format_type` and `output_mode`.

## Storing

At each deploy:

```bash
rails db:migrate db:schema:dump_better db:schema:store
```

`db:schema:store` reads what is on disk at `config.output_path`; it does not dump. The second task is there because Rails skips the dump after `db:migrate` in production by default. The app needs write access to the path.

1. Read the file, or concatenate the directory (`_header.sql`, then each numbered directory's `.sql` files, sorted). `_manifest.json` is not part of the hash.
2. Compute the MD5 of that content.
3. If it equals the latest version's `content_hash`, both are a file or both a directory, and that version could be restored (its text still has this hash, its ZIP holds the same files): print "No schema changes detected" and stop. Nothing is written, nothing is cleaned up.
4. Otherwise insert a row. Multi-file mode also stores a ZIP of the directory. The row is read back and checked as in step 1 of [Restoring](#restoring), except for what depends on the server. If a restore would refuse it, nothing is stored, no older version is deleted, and the task fails with the reason.
5. Delete the oldest versions beyond `schema_versions_limit`.

The file or directory on disk is never modified.

- Only the latest version counts: going back to an older schema stores a new row.
- Several servers may store at the same time during a deploy. They store one version, not one each.

If you call `SchemaVersions.store_current` in a transaction of your own:

| Database | What to know |
|---|---|
| All | Other servers that store wait until your transaction has ended |
| PostgreSQL | It must be `READ COMMITTED`, the default. Others cannot see what was stored since they began, and are refused |
| SQLite | It fails with "database is locked" when it has already read and another process has written since. Store before you read |
| MariaDB | It fails with "Record has changed since last read" when it has read the versions before another process stored one |

One gap, on MySQL and MariaDB: the very first version of an application can be stored twice, or one of two transactions storing it fails with a deadlock.

`Dumper#dump` with `store_version: true` (the default when `enable_schema_versions` is on and no argument is given) dumps and stores in one call. It raises if storing fails, for example when the versions table has not been migrated. The `db:schema:dump_better` task passes `store_version: false`.

## Listing and cleanup

```bash
rails db:schema:versions                # id, format, mode, files, database version, hash, created, size
rails db:schema:versions FORMAT=json    # the same as a JSON array
rails db:schema:cleanup                 # delete versions beyond schema_versions_limit
```

Cleanup runs by itself after every store that creates a row.

## Comparing versions

```bash
rails db:schema:diff                    # the two latest SQL versions
rails "db:schema:diff[3,5]"             # version 3 to version 5
rails "db:schema:diff[3]"               # version 3 to the database, also written [3,current]
```

The output lists objects, not lines: what was added, removed or changed, with [labels](guides/drift-check.md#labels-on-a-change) on changes that lose data or open access. [Exit status](usage.md#rake-tasks): 0 the same, 1 different, 2 could not compare.

## History of one object

```bash
rails "db:schema:history[users]"        # any object named users
rails "db:schema:history[users,table]"  # only the table
rails "db:schema:history[20260202120000,migration]"  # the version in which a migration arrived
```

Lists the versions in which the object was added, changed or removed, newest first. A routine is named without its arguments, an index without its table. When the oldest stored version already has the object, the task says so.

## Restoring

```bash
CONFIRM=1 rails db:schema:restore[5]
CONFIRM=1 VERSION_ID=5 rails db:schema:restore
```

Restore **replaces** the schema of the current database with the stored version:

1. Check the stored text against its hash and, for a multi-file version, its ZIP against the text. If either is damaged, or a multi-file version has no ZIP, it stops here, and nothing was changed. The same goes for a multi-file version of 0.3.1 or earlier in which a file does not end its last statement with `;`: its text does not tell where that file ended, so nothing can confirm the ZIP. The message says how to use the text instead.

   It also stops here, with nothing changed, when the version cannot be loaded: it is cut off, has `COPY ... FROM stdin`, conflict markers, a table created twice in one directory with other contents, or no statement, is a dump of another kind of database, or the server would not create the database again.

   On PostgreSQL and SQLite the version is then loaded into a temporary database, `<name>_restore_<random>` (on SQLite a temporary file), which is dropped again, also after Ctrl-C. A version that does not load is refused with the server's error, and nothing was changed. **There is no trial**, and a line on stderr says so, when the version has a statement that reaches out of its database (roles, databases, tablespaces, subscriptions, foreign servers, `dblink`, `pg_cron`, `ALTER SYSTEM`; on SQLite `ATTACH` and `VACUUM INTO`) or names its own database (`shop.public.orders`, `current_database()`), or when a `pg_hba.conf` or a pooler does not let the role into a second database with the same password. [What to do then](troubleshooting.md#a-schema-version-could-not-be-tried-out-in-a-temporary-database-first).

   On MySQL and MariaDB there is never a trial: a statement can name any database there, and events run at once, so it could change the real one. What only the server finds, such as a missing privilege, it finds after the purge.

   `SchemaVersions.restore` also refuses to run in an open transaction: it reconnects, which would roll that back.
2. Purge the database (on PostgreSQL the role needs `CREATEDB`, on MySQL and MariaDB the account needs `CREATE`; both are checked first): every table and all data are dropped, also the `better_structure_sql_schema_versions` table with the stored versions when it is in this database.
3. Load the version with `SchemaLoader`: the text, or for a multi-file version the files of its ZIP.
4. Record the environment and the schema checksum (`schema_sha1`) in `ar_internal_metadata`, as Rails' own schema load does.

Safeguards:

- Without `CONFIRM=1` the task aborts with a message naming the database and changes nothing.
- Rails' protected-environment check runs first (`db:check_protected_environments`): a production database is refused unless `DISABLE_DATABASE_ENVIRONMENT_CHECK=1` is set.

There is no rollback once the database is dropped. A load can still fail then when the version was not tried out: always on MySQL and MariaDB, elsewhere when the line on stderr said so. The message then names the command that loads the application's schema, and where in the temporary directory the version is kept, as a file or a directory, with the call that loads it once you have corrected it. The same message comes when you stop the restore with Ctrl-C or by closing the terminal; it is in the Rails log too. When the purge itself fails, for example with a timeout, the message says that the database **may still be there**: after a timeout or a lost connection the server can finish that on its own later. Look whether it is still there, and has its tables, before you load anything. Copy the version before a container is removed.

Back up data you need, and download the versions you want to keep (web UI or `SchemaVersion#content`) before restoring. The schema file or directory on disk is not touched; dump afterwards if it should match.

It works for `sql` and `rb` versions on every supported database.

## Ruby API

`BetterStructureSql::SchemaVersions` ([source](../lib/better_structure_sql/schema_versions.rb)):

| Method | Returns |
|---|---|
| `store_current(connection = BetterStructureSql.connection, config: BetterStructureSql.configuration)` | `StoreResult`. Raises `SchemaVersionError` when nothing is on disk at `output_path`. Never modifies the file or directory |
| `store(content:, content_hash:, format_type:, pg_version:, output_mode: 'single_file', zip_archive: nil, file_count: nil)` | `SchemaVersion`. No deduplication, no cleanup |
| `latest` | Newest `SchemaVersion` or `nil` |
| `all_versions` | Array, newest first |
| `find(id)` | `SchemaVersion` or `nil` |
| `count` | Integer |
| `by_format(format_type)` | Array for `'sql'` or `'rb'` |
| `table_exists?` | Whether there is a table to read versions from |
| `calculate_hash(content)` | MD5 hex digest |
| `latest_hash` | Hash of the newest version or `nil` |
| `hash_exists?(hash)` | Boolean |
| `find_by_hash(hash)` | Newest `SchemaVersion` with that hash, or `nil` |
| `cleanup!(config: BetterStructureSql.configuration)` | Number of versions deleted |
| `restore(version, db_config: ActiveRecord::Base.connection_db_config)` | Nothing. Checks the version (on PostgreSQL and SQLite in a temporary database), purges the database, loads the version, records the environment and `schema_sha1`. No confirmation and no protected-environment check: those belong to the rake task |

Query methods return `nil`, `[]`, `0` or `false` when the table does not exist; `store` and `store_current` raise. For a table that 0.1.0 created, which has no `content_hash`, all of them raise `SchemaVersionError` with the migration to run.

`BetterStructureSql::StoreResult`: `stored?`, `skipped?`, `version` (`nil` when skipped), `version_id`, `hash`, `total_count`.

`BetterStructureSql::SchemaVersion` is an ActiveRecord model:

| Member | Returns |
|---|---|
| `SchemaVersion.latest` | Newest record |
| Scopes `latest_first`, `oldest_first`, `recent(n)`, `by_format(type)`, `by_output_mode(mode)` | Relations |
| `#size`, `#formatted_size` | Bytes; `"45.2 KB"` |
| `#multi_file?`, `#zip_archive?` | Boolean |
| `#hash_matches?(hash)` | Boolean |
| `#extract_zip_to_directory(dir)` | `dir`, or `nil` without an archive |

Store a custom snapshot:

```ruby
content = File.read('db/structure.sql')
BetterStructureSql::SchemaVersions.store(
  content: content,
  content_hash: BetterStructureSql::SchemaVersions.calculate_hash(content),
  format_type: 'sql',
  pg_version: BetterStructureSql::DatabaseVersion.detect
)
```

Compare two versions:

```ruby
old, new = [3, 5].map { |id| BetterStructureSql::SchemaVersions.find(id).content }
diff = BetterStructureSql::SchemaDiff.new(old, new, dialect: :postgresql)
puts diff
diff.changes.select(&:destructive?).map(&:name)
```

Follow one object:

```ruby
BetterStructureSql::SchemaHistory.new('users').entries.each do |entry|
  puts "#{entry.created_at} version #{entry.version_id}: #{entry.change.action}"
end
```

## schema.rb

With `config.output_path = 'db/schema.rb'` the gem does not dump (Rails writes `schema.rb`), but `db:schema:store` stores that file with `format_type = 'rb'`. See [From schema.rb to structure.sql](migration-guides/from-schema-rb-to-structure-sql.md#keep-the-last-schemarb-as-a-stored-version).

## Browsing

Mount the engine to list, view, compare and download versions in a browser: [Web UI](features/web-ui.md).

## Sizing

- Each version stores the full schema text, and multi-file versions also store a ZIP. Keep `schema_versions_limit` low for large schemas.
- A ZIP holds at most 65,534 files, 800 MB uncompressed. A one-file-per-object dump with more objects cannot be stored; use `file_layout = :chunked`.
- On MySQL and MariaDB a versions table created before 0.4.0 holds 64 KB per version. Widen it: [Upgrading](upgrading.md#versions-table-on-mysql-and-mariadb).
