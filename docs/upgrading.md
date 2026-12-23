# Upgrading

Every change is in the [CHANGELOG](../CHANGELOG.md). This page is about what an upgrade does to your repository.

Going to 0.4.0:

| You have | Follow |
|---|---|
| 0.3.x | [Coming from 0.3.x](#coming-from-03x) |
| 0.2.x or older | [Coming from 0.2.x](#coming-from-02x) |

## Coming from 0.3.x

1. Update the gem, and nothing else in the same branch. If your Gemfile limits the version (`bundle add` writes `"~> 0.3.1"`), change that to `"~> 0.4.0"` first:

   ```bash
   bundle update better_structure_sql
   ```

2. Read [Breaking changes](#breaking-changes) and adjust the initializer.
3. Dump and commit. What the diff contains, and why: [Why the dump changes once](#why-the-dump-changes-once).

   ```bash
   rails db:schema:dump_better
   git add db/ && git commit -m "Dump the schema with better_structure_sql 0.4"
   ```

4. Check the result: what a dump of your database leaves out, and that the committed dump is the database.

   ```bash
   rails db:schema:doctor
   rails db:schema:verify
   ```

   The tasks of steps 3 and 4 are about the primary database. For each other one with an SQL schema there is `rails db:schema:dump_better:<name>`, `db:schema:doctor:<name>` and `db:schema:verify:<name>`.

5. Merge. From then on everyone who runs migrations needs the new version of the gem: an older one writes the old format back.

## Coming from 0.2.x

0.2.x left things out of the dump without saying so: `timestamp(6)` became `timestamp`, and `OWNED BY`, table storage parameters and `NOT VALID` were lost. It also wrote an empty table for a table of another schema. A database that was loaded from such a dump lacks them, and one that was built by migrations has them. The same application therefore gives two different dumps, depending on the database. The steps below separate the two diffs.

1. Update the gem, in a branch of its own. Check the minimum Ruby and Rails versions in the [gemspec](../better_structure_sql.gemspec). If your Gemfile limits the version of this gem, change that to `"~> 0.4.0"` first.

   ```bash
   bundle update better_structure_sql
   ```

2. Read the `Upgrading` section of 0.3.0 in the [CHANGELOG](../CHANGELOG.md), which covers access to the web UI and `db:schema:restore`, and [Breaking changes](#breaking-changes) below.
3. Load the committed schema into a new, empty database, dump it, commit. This diff is formatting only:

   ```bash
   export DATABASE_URL=postgresql://localhost/myapp_upgrade     # a name that does not exist yet
   rails db:create db:schema:load_better db:schema:dump_better
   unset DATABASE_URL
   git add db/ && git commit -m "Format the schema dump with better_structure_sql 0.4"
   ```

4. Dump a database that was built by your migrations and commit again. This diff is what 0.2.x had lost. Read it: it is what production has.

   ```bash
   rails db:schema:dump_better
   git add db/ && git commit -m "Dump what earlier versions left out"
   ```

   You have no such database? Let the migrations build the one of step 3 again, then commit as above:

   ```bash
   DATABASE_URL=postgresql://localhost/myapp_upgrade rails db:migrate:reset db:schema:dump_better
   ```

   Not `db:create db:migrate`: Rails 8 loads the committed dump into an empty database before it migrates.

5. Test databases, once each, on every machine. 0.2.x did not record the environment of a database it loaded, so Rails refuses to replace it (`ActiveRecord::NoEnvironmentInSchemaError`), and the tests go on with the old schema:

   ```bash
   RAILS_ENV=test rails db:environment:set
   ```

6. Everyone replaces a development database that was loaded from an old dump. **This deletes its data:**

   ```bash
   rails db:environment:set db:drop db:create db:schema:load
   ```

7. Search your application for code that reads the dump or patches the gem: [below](#code-that-reads-the-dump).
8. Check the result:

   ```bash
   rails db:schema:doctor
   rails db:schema:verify
   ```

### Code that reads the dump

Names are quoted since 0.3.0: `CREATE TABLE IF NOT EXISTS "posts" (`. A regular expression that expects `posts (` matches nothing, and one that waits for `);` runs past a table with storage parameters, which ends in `) WITH (...);`. These read both formats:

```ruby
/^CREATE TABLE IF NOT EXISTS "?(\w+)"? \((.*?)^\)/m
/^ALTER TABLE (?:public\.)?"?(\w+)"? ADD CONSTRAINT "?\w+"? FOREIGN KEY \(([^)]+)\)/
```

### Patches of the gem

Remove patches of `BetterStructureSql::Introspection` or of a generator. A dump asks the adapter directly, so a patched `Introspection` method changes nothing and nothing tells you. Composite foreign keys, the usual reason for such a patch, are correct since 0.3.0.

## Why the dump changes once

This section compares 0.4.0 with 0.3.x. Coming from 0.2.x, the format changes of 0.3.0 come on top, such as quoted names: see the [CHANGELOG](../CHANGELOG.md).

0.4.0 dumps much of what earlier versions left out without saying so. The new lines are not changes to your database: they were always there. Expect them only where your schema uses the feature.

**Every dump:** a line break at the end of the single file, of `_header.sql` and of `_manifest.json`. A schema without tables loses its empty `-- Tables` heading. In a schema of plain tables, indexes and foreign keys that is the whole diff: checked on PostgreSQL by dumping one database with 0.3.1 and with 0.4.0.

**New statements**, where the database has the object:

| Database | Added |
|---|---|
| PostgreSQL | Row level security and policies, rules, collations, text search configurations, aggregates, extended statistics; comments on constraints, triggers, types, sequences and the rest; `CLUSTER ON`, `REPLICA IDENTITY`, column storage, compression and statistics targets; settings, constraints and indexes one partition has of its own; extensions in `pg_catalog`, such as `pg_cron` |
| MySQL, MariaDB | Events; partitions; comments and more table options inside `CREATE TABLE` and `CREATE INDEX`; sequences and packages on MariaDB; `SET sql_mode` pairs around routines, triggers and events |
| SQLite | Virtual tables. Their shadow tables disappear |

**Changed statements:**

| Object | Change |
|---|---|
| Constraints | `INCLUDE`, `WITH (...)` and `DEFERRABLE` of primary and unique keys are kept |
| Domains, composite types | Collations are kept; a `NOT VALID` check moves to its own `ALTER DOMAIN` |
| Partitions that differ from their parent: column order, a default, `NOT NULL`, the key | A table of its own, then `ATTACH PARTITION`. The difference was lost before |
| `NOT NULL` constraints with a name of their own | `CONSTRAINT "name" NOT NULL` on PostgreSQL 18 and newer. Renaming a table or column leaves such names behind |
| Indexes of partitioned tables | `ON ONLY`, followed by the partitions' own indexes, where a partition differs from its parent |
| Serial sequences of unlogged tables | `CREATE UNLOGGED SEQUENCE` on PostgreSQL 15 and newer. PostgreSQL 14 cannot load that |
| Function bodies, comments, literals | Blank lines and spaces at line ends are kept. They were removed before, inside the text too |
| Triggers | MySQL and SQLite: in firing order where it differs from the order of names |
| MySQL, MariaDB: comments | Inside `CREATE TABLE` and `CREATE INDEX`. There is no section of comments any more |
| MySQL, MariaDB: columns | `timestamp NULL` spelled out; binary defaults, spatial indexes and key prefix lengths corrected; an emoji in a `CHECK`, a generated column or an expression default is no longer replaced by other characters |
| MySQL, MariaDB: tables on another server (`FEDERATED`, `CONNECT`, `SPIDER`, `SPHINX`), the views and triggers on them, and views that read something that no longer exists | Gone from the dump: [why](known-limits.md#not-part-of-a-dump) |
| MySQL, MariaDB: a `collation:` in `config/database.yml` that is not the server's default, with views or stored code | A line `SET collation_connection = '...';` at the top: the code compares strings under the collation it was created with |

**MySQL and MariaDB, `TIMESTAMP` defaults:** a table with a fixed one, such as `'2024-01-01 12:00:00'`, stands between two `SET` lines for `time_zone`, and the default is in UTC. The text may change; the moment does not. Before, it moved when dump and load ran in different time zones. The start of MariaDB's `SYSTEM_TIME` partitions is written the same way.

**MySQL with `strict: false` in `config/database.yml`,** or with a `sql_mode` of its own: every routine and trigger gets a pair of `SET` lines. A large diff once, and harmless. It keeps the meaning of the code, which depends on the mode it was created under.

**Spelling:** some expressions in PostgreSQL views, indexes and constraints change to the form they have after a reload, as `IN` lists in checks did in 0.3.1: [Spelling](features/multi-database.md#spelling).

**Order:** objects that need each other move so that the dump loads, for example a function that a column default calls. A dump that loaded before keeps its order.

After this one dump, the same schema gives the same bytes again.

## Breaking changes

| Change | What to do |
|---|---|
| `config.schemas` accepts only `['public']`. Other values had no effect | Remove the line |
| On/off options accept only `true` and `false`; the string `'false'` used to mean on | `config.include_views = ENV['...'] == 'true'` |
| `config.include_rules` works, and is on by default | Set it to `false` to leave rules out |
| `rails generate better_structure_sql:install` turns on `replace_default_dump` and `replace_default_load`, and no longer creates the versions table. An existing initializer is kept | `--schema-versions` creates the table; `--skip-migration` is gone |
| `db:schema:dump_better` refuses an `output_path` ending in `.rb`. It used to write SQL into `schema.rb` | Use a `.sql` path or a directory |
| `SchemaLoader` raises `SchemaLoader::LoadError` for a failing statement, with file and line. It used to be `ActiveRecord::StatementInvalid`, which is now the `cause` | Rescue `BetterStructureSql::Error` |
| A load refuses a database that already has tables of the schema. It used to skip them and record their migrations as run | `rails db:drop db:create db:schema:load`, or `rails db:migrate` to update a database |
| Removed: `config.postgresql`, `Adapters::*Config`, `Formatter`, `Generators::PragmaGenerator`, `Registry.clear_cache!`, `BetterStructureSql.configured?`, `major_version` and `minor_version` of adapters and `PgVersion`, `PgVersion.parse_version`, `SchemaVersions.calculate_hash_from_file`, `calculate_hash_from_directory`, `read_and_hash_content`, `ZipGenerator.create_from_directory` | No replacement: the gem no longer uses them |
| `SchemaVersions.latest_hash`, `hash_exists?`, `find_by_hash`, `store` and `cleanup!` no longer take a connection. They ignored it | Drop the argument; `cleanup!(config:)` takes a configuration |
| MySQL: the columns in `Introspection.fetch_tables` lost `:data_type`, `:column_type`, `:length`, `:precision`, `:scale` and `:extra`, and `fetch_indexes` lost `:type`; `:charset` and `:collation` are `nil` when a column has those of its table; `:table` of `fetch_triggers` is `:table_name`, as on the other databases | Read `:type` and `:attributes` of a column, `:definition` of an index and `:table_name` of a trigger |
| PostgreSQL: the `:indexes` of `Introspection.fetch_materialized_views` are hashes instead of SQL strings | Read `:definition` of each |
| MySQL: a load starts from the server's default collation, not from the `collation:` in `database.yml` | Only for hand-written code that names no collation: put `SET collation_connection = '...';` at the top of the file |
| Hand-written PostgreSQL schemas: loads run in transactions, so `CREATE INDEX CONCURRENTLY` in one fails. The gem never writes that | Remove `CONCURRENTLY`: the database is empty |
| Web UI: a single-file download is named `schema_version_<id>.sql` or `.rb`. It was `structure.sql` or `structure.rb` | Adjust scripts that use the name |
| Hand-written `.sql` files in a schema directory are kept. A dump used to delete them, and the loader runs them | Move them out if they should not load |
| Web UI: the engine sends its own Content Security Policy | An overridden engine layout must not load assets from another host |

Applications with several databases: a database other than the primary that has only a Ruby schema file, such as `db/queue_schema.rb` of Solid Queue, keeps it. It used to be ignored with `replace_default_dump` on.

## Versions table on MySQL and MariaDB

The versions table of earlier releases holds at most 64 KB per version on MySQL and MariaDB. A larger schema could not be stored. Widen it once, in a migration (`rails generate migration WidenSchemaVersions`); other databases need nothing:

```ruby
def change
  change_column :better_structure_sql_schema_versions, :content, :text, limit: 16.megabytes, null: false
  change_column :better_structure_sql_schema_versions, :zip_archive, :binary, limit: 16.megabytes
end
```

## Worth switching on

| Feature | Page |
|---|---|
| `db:schema:verify` in CI | [Drift check in CI](guides/drift-check.md) |
| `file_layout = :per_object` and the merge driver | [Large schemas and merge conflicts](guides/large-schemas.md) |
| `db:schema:map` for people and coding agents | [Usage](usage.md#a-map-of-the-schema) |
