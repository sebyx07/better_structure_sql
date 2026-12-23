# Usage

## Rake tasks

| Task | Does |
|---|---|
| `db:schema:dump_better` | Dump to `config.output_path`; print size, object counts and time |
| `db:schema:load_better` | Execute the file or directory at `config.output_path`, then record the environment and the schema checksum, as Rails does |
| `db:schema:verify` | Compare the committed dump with the database: [drift check in CI](guides/drift-check.md) |
| `db:schema:doctor` | Report what a dump leaves out and settings that do not work: [below](#check-what-a-dump-leaves-out) |
| `db:schema:map` | Print a short Markdown map of the schema: [below](#a-map-of-the-schema) |
| `db:schema:store` | Store the dump on disk as a [schema version](schema_versions.md); skip when unchanged |
| `db:schema:versions` | List stored versions. `FORMAT=json` for a JSON array |
| `db:schema:diff[FROM,TO]` | Compare two stored versions, or one with the database |
| `db:schema:history[OBJECT,TYPE]` | List the stored versions in which an object changed. `TYPE` (`table`, `view`, ...) is optional |
| `db:schema:cleanup` | Delete versions beyond `schema_versions_limit` |
| `db:schema:restore[ID]` | **Purge the database**, then load a stored version. Needs `CONFIRM=1` |

With `replace_default_dump` and `replace_default_load`, which the install generator turns on, Rails' own tasks (`db:migrate`, `db:schema:dump`, `db:schema:load`, `db:setup`, `db:prepare`, `db:test:prepare`) use this gem, and `dump_better` / `load_better` are not needed.

Exit status: 0 when done or nothing to do, 1 when the task could not do what was asked, with the reason and the next step on standard error. `verify` and `diff` differ: 1 means a difference was found, 2 that they could not compare, for example because the database does not answer. `doctor` exits 1 when it finds an error. `history` exits 2 when no stored version has the object or the database does not answer.

`load_better` and `restore` refuse protected environments, like `db:schema:load`. `load_better` does not drop anything first: load into an empty database.

An application with several databases gets one task per database, as Rails does: `db:schema:dump_better:<name>`, `db:schema:load_better:<name>`, `db:schema:verify:<name>`, `db:schema:doctor:<name>`. The tasks for schema versions work on the primary database.

## Everyday work

| You want to | Run |
|---|---|
| Change the schema | `rails db:migrate`, then commit the migration together with the dump |
| Create a database from the dump | `rails db:create db:schema:load` |
| Check the dump before a pull request | `rails db:schema:verify` |
| Record the schema of a deploy | `rails db:migrate db:schema:dump_better db:schema:store` |

## Check what a dump leaves out

`rails db:schema:doctor` looks at the database, the files on disk and the configuration:

```
$ rails db:schema:doctor
Warnings (1)
  * Not in the dump: schema audit (only schema public is dumped; it has 1 table)
    To do: Create it in a step of its own when a database is set up from the dump
```

| Severity | Means | Examples |
|---|---|---|
| Errors | A dump, a load or a task fails | A table that needs an object of another schema, objects that need each other, an output path that cannot be written, a missing schema versions table |
| Warnings | Something is missing or stale, and nothing fails | Objects outside `public`, objects the MySQL account may not see, an `include_*` option that hides existing objects (a load fails all the same when a table needs one), a dump ignored by git, a leftover dump of another layout, a `replace_default_*` option without effect |
| Left out on purpose | What belongs to a server or an account, not to a schema | Grants, foreign servers, subscriptions, database settings |

It exits 1 on errors, and with `STRICT=1` on warnings too.

Every dump also looks for objects the gem cannot dump and writes one line to the Rails log: `[BetterStructureSql] The dump leaves out: schema (1). Details: rails db:schema:doctor`. What an `include_*` option leaves out is only in the doctor's report.

## A map of the schema

A dump says everything and is long. `rails db:schema:map` prints one line per table with its columns, keys and relations, the enums, and a [Mermaid](https://mermaid.js.org) diagram of the relations. It is meant for people new to the project and for coding agents.

```
$ rails db:schema:map
# Schema map

`*` primary key, `!` not null, `=` unique, `->` foreign key, `~>` named like a foreign key but not one

## Tables (2)

- **posts** (Articles written by users): id* bigint, user_id! -> users, title! varchar, state! post_state, parent_id -> posts, timestamps
- **users**: id* bigint, email!= varchar, nickname varchar, timestamps

## Enums (1)

- **post_state**: draft, published
```

| Variable | Effect |
|---|---|
| `TABLES=users,orders` | Only these tables and the ones they connect to |
| `OUT=docs/schema.md` | Write a file instead of printing |

A diagram with more than 60 relations is not drawn: use `TABLES=` for a part of the schema.

## When a load fails

The error names the file, the line and the statement:

```
db/structure.sql:34: PG::UndefinedObject: ERROR:  type "varchr" does not exist
LINE 4:   "title" varchr NOT NULL,
                  ^
Statement: CREATE TABLE IF NOT EXISTS "posts" (
```

A database that already has tables of the schema is refused before anything is executed.

What a failed load leaves behind:

| Database | After a failure |
|---|---|
| PostgreSQL | Nothing, up to 500 statements. A longer load is committed in parts of 500 |
| SQLite | Nothing but the PRAGMAs of the database file the dump starts with, such as `user_version` |
| MySQL, MariaDB | Everything before the failing statement: the server commits after each one |

## Ruby API

```ruby
BetterStructureSql::Dumper.new.dump(store_version: false)
BetterStructureSql::SchemaLoader.new.load                 # or .load('db/schema')
BetterStructureSql::SchemaLoader.new.load_and_record      # also records environment and checksum
```

| Call | Returns |
|---|---|
| `Dumper.new(config, connection).dump` | One file: the SQL, a `String`. Directory: a `Hash` of relative path (`'05_tables/000001.sql'`) to content, without `_header.sql` and `_manifest.json`. Both arguments of `new` are optional |
| `SchemaLoader.new(config).load(path)` | Nothing to rely on. Raises `SchemaLoader::LoadError` when the path is missing, the database already has tables of the schema, or a statement fails. A path ending in `.rb` goes to Rails' own loader |

`dump` stores a schema version too when `enable_schema_versions` is on, unless it gets `store_version: false`. It raises when storing fails.

Files are written to a temporary file and renamed, so an interrupted dump never leaves half a file, and a file whose content did not change is not touched.

`BetterStructureSql::Introspection` reads the catalog without dumping: `Introspection.fetch_tables(connection)`, `fetch_indexes`, `fetch_views` and so on return arrays of hashes, on every supported database.

Schema versions: [Ruby API](schema_versions.md#ruby-api). Diffs: [Read the result in Ruby](guides/drift-check.md#read-the-result-in-ruby).

## Events

Dumps, loads and stores send `ActiveSupport::Notifications` events:

| Event | Payload |
|---|---|
| `dump.better_structure_sql` | `:output_path`, `:layout` (`:single_file`, `:chunked`, `:per_object`), `:objects` (statements per section, `{ tables: 12, indexes: 30 }`), `:file_count` (without `_header.sql`) |
| `load.better_structure_sql` | `:path`, `:file_count`, `:statement_count` (the last two not for a `.rb` schema) |
| `store.better_structure_sql` | `:output_path`, `:stored` (`false` when nothing changed), `:version_id`, `:content_hash` |

A failed operation has `:exception` and `:exception_object`, as in Rails, and leaves out what it did not get to.

```ruby
ActiveSupport::Notifications.subscribe('dump.better_structure_sql') do |event|
  Rails.logger.info("Schema dump: #{event.duration.round} ms, #{event.payload[:objects]}")
end
```

## Errors

All inherit from `BetterStructureSql::Error`.

| Class | Raised when |
|---|---|
| `ConfigurationError` | An option has an invalid value |
| `AdapterError` | The database is not supported, or its driver gem is missing |
| `SchemaLoader::LoadError` | A schema is missing, the database already has its tables, or a statement fails |
| `SchemaVersionError` | A version cannot be stored, found, compared or restored |
| `FileError` | A dump to compare is missing, or a dump needs the name of a hand-written file |
| `IntrospectionError`, `GenerationError` | The database has something the gem cannot read or write. It fails instead of leaving it out |
| `ZipGenerator::ZipError` | A stored ZIP is damaged, unsafe or too large |

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `Schema versioning is not enabled.` | Set `config.enable_schema_versions = true`. |
| `Schema versions table does not exist` | `rails generate better_structure_sql:migration`, then `rails db:migrate`. |
| `No schema found at ...` from `db:schema:store` | The task stores what is on disk. Run `rails db:schema:dump_better` first. |
| `The database has tables of this schema already` | A schema loads into an empty database: `rails db:drop db:create db:schema:load`. To update the one you have, run `rails db:migrate`. |
| An object is missing from the dump | `rails db:schema:doctor` names most of what is left out and why. The rest is on [Known limits](known-limits.md#not-part-of-a-dump). |
| Two dumps differ although nobody changed the schema | Did both come from the same major version of the server? Between two of them [a few spellings](known-limits.md#between-server-versions) differ. Otherwise it is a bug: please report it with the two versions of the statement. |
