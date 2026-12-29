# Upgrading

Every change is in the [changelog](../CHANGELOG.md), one page per version. This page is about what an upgrade does to your repository.

| You have | Follow |
|---|---|
| 0.4.x | [Coming from 0.4.x](#coming-from-04x) |
| 0.3.x | [Coming from 0.3.x](#coming-from-03x) |
| 0.2.x or older | [Coming from 0.2.x](#coming-from-02x) |

## Every upgrade

1. Update the gem, and nothing else in the same branch. If your Gemfile limits the version (`bundle add` writes `"~> 0.4.0"`, for example), change that first, otherwise `bundle update` stays below the next release:

   ```bash
   bundle update --conservative better_structure_sql
   ```

   Without `--conservative`, an update from 0.4 or older also moves Rails and the gems it needs, because the gem depended on all of `rails`.

2. Read the breaking changes for the version you come from, and adjust the initializer.
3. Dump and commit the result on its own, so that nobody has to look for a schema change in it:

   ```bash
   rails db:schema:dump_better
   git add db/ && git commit -m "Dump the schema with the new better_structure_sql"
   ```

4. Check what a dump of your database leaves out, and that the committed dump is the database:

   ```bash
   rails db:schema:doctor
   rails db:schema:verify
   ```

   The tasks of steps 3 and 4 are about the primary database. For each other one with an SQL schema there is `rails db:schema:dump_better:<name>`, `db:schema:doctor:<name>` and `db:schema:verify:<name>`.

5. Merge. From then on everyone who runs migrations needs the new version of the gem: an older one writes the old format back.

## Coming from 0.4.x

Follow [Every upgrade](#every-upgrade). For step 2:

| Breaking change | What to do |
|---|---|
| `_manifest.json` has no counts of files and lines any more, and its class `ManifestGenerator` is gone | Delete a spec that compares the manifest with the files: nothing in it can go out of date now. `db:schema:verify` compares the SQL files with the database. It does not read the manifest |
| The gem brings no database driver any more. It used to bring `pg` | `pg` has to be in your Gemfile, where `rails new` puts it. Without it Rails says "Error loading the 'postgresql' Active Record adapter" and "pg is not part of the bundle": run `bundle add pg` |
| PostgreSQL: `Introspection.fetch_sequences` no longer lists the sequence of a serial key | Read it from `fetch_tables`: the column has `:serial`, such as `'bigserial'`, next to `:type` and `:default` |
| MySQL, MariaDB: the event `dump.better_structure_sql` has no `:indexes` and `:foreign_keys` in `:objects`, because they are part of the tables now | Adjust a subscriber that reads them |
| `PgVersion`, the old name of `DatabaseVersion`, is gone | Write `BetterStructureSql::DatabaseVersion` |
| `rails db:schema:doctor` exits 2 when it could not check, because the database does not answer or a setting is wrong. `db:schema:verify`, `diff` and `history` exit 2 for a missing privilege or an unexpected error as well. All of these were 1 | Look at a script that uses the status: 1 only means now that the task found an error or a difference. In Ruby, `Doctor#findings` raises `ConfigurationError` for a wrong setting |
| It depends on the parts of Rails it uses, `railties`, `activerecord` and `actionpack`, not on `rails` | Nothing, when `rails` is in your Gemfile. Otherwise name the other parts you use |

The dump of step 3 changes:

| Database | What changes in the dump |
|---|---|
| All, in a directory | The versions in `20_migrations` stand in one `INSERT` in one file, however many there are. With `:per_object` that file is `schema_migrations.sql`. It was `000001.sql` |
| PostgreSQL | An [ordinary auto-increment key](features/multi-database.md#auto-increment-keys) is written as `"id" bigserial` inside `CREATE TABLE`, without `CREATE SEQUENCE`, `nextval` and `OWNED BY`. It creates the same database. A real application's schema with 96 such keys went from 837 to 645 statements, and from 3,188 to 2,611 lines. With `uuid` keys the dump hardly changes. What uses the sequence of such a key, for example a copy made with `LIKE ... INCLUDING ALL`, stands after its table now, so it can move once. Your keys did not become `bigserial`? [They may have lost their sequences](#keys-that-lost-their-sequences) |
| SQLite | Indexes and views lose the comment that Rails' query log tags leave behind them, `/*application='Blog'*/`. A new Rails application has the tags in development only, so its dumps differed between environments |
| MySQL, MariaDB | Indexes and foreign keys move into `CREATE TABLE`, and the dump starts with `SET foreign_key_checks = 0`. The directories `06_indexes` and `07_foreign_keys` go away. A load is about six times as fast: 100 tables with 3 indexes and 2 foreign keys each took 1.0 seconds instead of 5.9 on MySQL, and 0.18 instead of 1.07 on MariaDB |
| MySQL, MariaDB | Routines, triggers and events lose the same comment as on SQLite |
| MySQL, MariaDB | Statements move once. Names are sorted by their bytes now, upper case first, then `_`, then lower case: `article_tags` comes before `articles`. Before, each server had an order of its own. The triggers of a table stand in the order `BEFORE`, `AFTER`, then `INSERT`, `UPDATE`, `DELETE`, then as they fire |
| MariaDB, with `config.sort_tables = false`, which installers before 0.4 wrote | The tables are sorted by name now, not in the order of the server's collation |
| MySQL, MariaDB, corrected, rare | A table with an `ENUM` or `SET` that lists a value twice, and on MariaDB one with a foreign key that could cascade a `NULL` to a `NOT NULL` column, stands between two `SET` lines for `sql_mode`. A foreign key that was written before the table it refers to has the column names of that table, in their upper and lower case |
| MySQL, MariaDB, corrected, rare | A column created as `AUTO_INCREMENT NULL` keeps its `NULL`. Before, it was `NOT NULL` after a load, so a database loaded from an older dump has it that way: compare it with production |
| PostgreSQL, corrected, rare | A table that got an `INHERITS` parent after it was created: its columns, their comments and the columns of its extended statistics have the order they have after a load |
| PostgreSQL, corrected, rare | An identity sequence that is logged while its table is `UNLOGGED`, or the other way round, gets an `ALTER SEQUENCE ... SET LOGGED` or `SET UNLOGGED` |
| PostgreSQL, corrected, rare | With `include_sequences = false` there is no `ALTER SEQUENCE ... OWNED BY` any more for the sequences that this leaves out |
| PostgreSQL, corrected, rare | A `NATURAL` join without a common column is written with `ON (true)`, as after a load |
| PostgreSQL, corrected, rare | The index of an `EXCLUDE` constraint with a statistics target gets an `ALTER INDEX ... SET STATISTICS` |
| PostgreSQL, corrected, rare | A domain without a default, over a domain that has one, gets an `ALTER DOMAIN ... DROP DEFAULT`. Before, it had that default after a load, so compare a database loaded from an older dump with production |
| PostgreSQL, corrected, rare | A `NOT VALID` constraint moves from "Table Settings" back to its table when only temporary tables, foreign tables or tables of another schema inherit from that table |

`db:schema:verify`, `diff` and `history` read both formats: what this table lists is no difference for them, but the rows marked as corrected can be one. So CI does not turn red before you dump again, unless your schema has one of these rare cases. A few more corrections are in the [changelog](../CHANGELOG.md), under "Fixed".

One change for code that calls `BetterStructureSql::Introspection` on MySQL or MariaDB, whose hashes are [not covered](versioning.md#not-covered) by the version number: `fetch_foreign_keys` has no `:settings` any more, and `fetch_indexes` has every key of a table, also the one that an `AUTO_INCREMENT` column needs.

### Branches that are open during the switch

They still have the old format, so git reports conflicts in the dump, once. Do not resolve them by hand: the next dump writes over them. On each branch, after the upgrade is merged:

```bash
git merge main       # conflicts in the dump are expected; resolve only those in other files
bundle install
rails db:migrate     # runs the migrations of main, and writes the dump of both branches
git add -A db/       # -A, because files of a directory disappear
git commit
```

### Worth taking: one file per object

If your dump is a directory, `config.file_layout = :per_object` gives each table, view and function a file and a history of its own: [the reasons, and the price](guides/large-schemas.md#one-file-per-object). The next dump replaces all files once. Do it in the same pull request as the upgrade, so that open branches go through this only once. Without the line you keep your files.

## Coming from 0.3.x

Follow [Every upgrade](#every-upgrade). For step 2 read [Breaking changes](#breaking-changes) and those of [0.4.x](#coming-from-04x). The diff of step 3 contains what [Why the dump changes once](#why-the-dump-changes-once) lists, and the changes under 0.4.x.

> [!WARNING]
> Earlier versions did not dump row level security. A PostgreSQL database that was created from such a dump filters no rows, and nothing told you. If you use policies, run `rails db:schema:verify` with the new dump against every database that was loaded from an old one.

## Coming from 0.2.x

0.2.x left things out of the dump without saying so:

| Database | Lost or wrong in its dump |
|---|---|
| PostgreSQL | `timestamp(6)` became `timestamp`. `OWNED BY`, table storage parameters and `NOT VALID` are missing. A table of another schema is there as an empty table |
| MySQL, MariaDB | `AUTO_INCREMENT` is missing from every key. `datetime(6)` became `datetime`, `int unsigned` became `int`, and a column lost its own character set. A view names the database it was dumped from, and reads the tables of that one wherever you load it |
| SQLite | `varchar` became `text`, `integer(2)` became `integer`. `AUTOINCREMENT`, the names of foreign keys, the condition of a partial index, and the tables `schema_migrations` and `ar_internal_metadata` are missing |

A database that was loaded from such a dump lacks them, and one that was built by migrations has them. The same application therefore gives two different dumps, depending on the database. The steps below separate the two diffs.

1. Update the gem, in a branch of its own. Check the minimum Ruby and Rails versions in the [gemspec](../better_structure_sql.gemspec). If your Gemfile limits the version of this gem, change that first.

   ```bash
   bundle update --conservative better_structure_sql
   ```

2. Read [Upgrading to 0.3.0](changelog/0.3.0.md#upgrading), which covers access to the web UI and `db:schema:restore`, then [Breaking changes](#breaking-changes) and those of [0.4.x](#coming-from-04x).
3. Load the committed schema into a new, empty database, dump it, commit. This diff is formatting only:

   ```bash
   # A name that does not exist yet. On SQLite: sqlite3:storage/myapp_upgrade.sqlite3
   export DATABASE_URL=postgresql://localhost/myapp_upgrade
   rails db:create db:schema:load_better db:schema:dump_better
   unset DATABASE_URL
   git add db/ && git commit -m "Format the schema dump with the new better_structure_sql"
   ```

   What 0.2.x could load, the new version loads with the same result. Some of its files load with no version: those with a view on SQLite, a `json` column on MariaDB, or a default with a quote in it (`it's`) on MySQL. On MySQL and MariaDB a view also stops the load when the database it names is not on the server. If yours is one of these, leave this step out. Step 4 needs no old dump, and gives you both diffs in one.

4. Dump a database that was built by your migrations and commit again. This diff is what 0.2.x had lost. Read it: it is what production has. On PostgreSQL, MySQL and MariaDB every auto-increment key is in it, on SQLite nearly every table.

   ```bash
   rails db:schema:dump_better
   git add db/ && git commit -m "Dump what earlier versions left out"
   ```

   You have no such database? Let the migrations build the one of step 3 again, then commit as above:

   ```bash
   export DATABASE_URL=postgresql://localhost/myapp_upgrade
   rails db:drop
   rm -r db/structure.sql      # or db/schema. Rails 8 would load it instead of running the migrations
   rails db:create db:migrate
   rails db:schema:dump_better
   unset DATABASE_URL
   ```

5. Test databases, once each, on every machine. 0.2.x did not record the environment of a database it loaded, so Rails refuses to replace it (`ActiveRecord::NoEnvironmentInSchemaError`), and the tests go on with the old schema:

   ```bash
   RAILS_ENV=test rails db:environment:set
   ```

6. Everyone replaces a development database that was loaded from an old dump. **This deletes its data,** and with several databases that of all of them, unless you [name the one](troubleshooting.md#the-database-has-tables-of-this-schema-already) in each `drop`, `create` and `load`:

   ```bash
   rails db:environment:set db:drop db:create db:schema:load
   ```

7. If you store schema versions in a table that 0.1.0 created: it has no column `content_hash`. The tasks stop and print the migration to run.
8. Search your application for code that reads the dump or patches the gem: [below](#code-that-reads-the-dump).
9. Check the result:

   ```bash
   rails db:schema:doctor
   rails db:schema:verify
   ```

### Keys that lost their sequences

0.2.x did not dump which column a sequence belongs to. A PostgreSQL database that was once loaded from such a dump still does not know it, whatever version of the gem you have used since, and dropping a table leaves its sequence behind. A database made by your migrations knows it, so the two give different dumps.

You see it in the dump: there is a `CREATE SEQUENCE` for `posts_id_seq`, although `posts.id` is an ordinary key, and no `ALTER SEQUENCE ... OWNED BY` for it. A migration with a line for each such key repairs it. Where the database is right, it changes nothing:

```ruby
def up
  execute 'ALTER SEQUENCE posts_id_seq OWNED BY posts.id'
  execute 'ALTER SEQUENCE tags_id_seq AS integer OWNED BY tags.id' # a key of type integer
end
```

`AS integer` is there because 0.2.x lost the type of the sequence as well. The migration does not bring back what else 0.2.x left out, such as the precision of `timestamp(6)`. Step 6 above does, with a new database.

### Keys without AUTO_INCREMENT

A MySQL or MariaDB database that was once loaded from a 0.2.x dump has no `AUTO_INCREMENT`, and an insert without an id fails there: `Field 'id' doesn't have a default value`. This lists the integer keys without it:

```sql
SELECT table_name, column_name FROM information_schema.columns
WHERE table_schema = DATABASE() AND column_key = 'PRI'
  AND data_type IN ('int', 'bigint') AND extra NOT LIKE '%auto_increment%';
```

A key can be like that on purpose, for example one of several columns. If the others are in the list, replace the database: step 6 above.

### Code that reads the dump

Names are quoted since 0.3.0: `CREATE TABLE IF NOT EXISTS "posts" (`. A regular expression that expects `posts (` matches nothing, and one that waits for `);` runs past a table with storage parameters, which ends in `) WITH (...);`. These read both formats:

```ruby
/^CREATE TABLE IF NOT EXISTS "?(\w+)"? \((.*?)^\)/m
/^ALTER TABLE (?:public\.)?"?(\w+)"? ADD CONSTRAINT "?\w+"? FOREIGN KEY \(([^)]+)\)/
```

### Patches of the gem

Remove patches of `BetterStructureSql::Introspection` or of a generator. A dump asks the adapter directly, so a patched `Introspection` method changes nothing and nothing tells you. Composite foreign keys, the usual reason for such a patch, are correct since 0.3.0.

## Why the dump changes once

From 0.3.x to 0.4.0. Coming from 0.2.x, the [format changes of 0.3.0](changelog/0.3.0.md#changed) come on top, such as quoted names.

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
| `NOT NULL` constraints with a name of their own | `CONSTRAINT "name" NOT NULL`, on servers that keep these names. Renaming a table or column leaves such names behind |
| Indexes of partitioned tables | `ON ONLY`, followed by the partitions' own indexes, where a partition differs from its parent |
| Sequences of unlogged tables that are not part of a serial key | `CREATE UNLOGGED SEQUENCE`, on [servers that have it](known-limits.md#between-server-versions). Older ones cannot load that |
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

From 0.3.x to 0.4.0:

| Change | What to do |
|---|---|
| `config.schemas` accepts only `['public']`. Other values had no effect | Remove the line |
| On/off options accept only `true` and `false`; the string `'false'` used to mean on | `config.include_views = ENV['...'] == 'true'` |
| `config.include_rules` works, and is on by default | Set it to `false` to leave rules out |
| `rails generate better_structure_sql:install` turns on `replace_default_dump` and `replace_default_load`, and no longer creates the versions table. An existing initializer is kept | `--schema-versions` creates the table; `--skip-migration` is gone |
| `db:schema:dump_better` refuses an `output_path` ending in `.rb`. It used to write SQL into `schema.rb` | Use a `.sql` path or a directory |
| `SchemaLoader` raises `SchemaLoader::LoadError` for a failing statement, with file and line. It used to be `ActiveRecord::StatementInvalid`, which is now the `cause` | Rescue `BetterStructureSql::Error` |
| A load refuses a database that already has tables of the schema. It used to skip them and record their migrations as run | `rails db:drop db:create db:schema:load`, or `rails db:migrate` to update a database |
| Removed: the `postgresql` settings of the configuration, `Adapters::*Config`, `Formatter`, `Generators::PragmaGenerator`, `Registry.clear_cache!`, `BetterStructureSql.configured?`, `major_version` and `minor_version` of adapters, `major_version`, `minor_version` and `parse_version` of `PgVersion` (the name itself is [gone as well](#coming-from-04x)), `SchemaVersions.calculate_hash_from_file`, `calculate_hash_from_directory`, `read_and_hash_content`, `ZipGenerator.create_from_directory` | No replacement: the gem no longer uses them |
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
