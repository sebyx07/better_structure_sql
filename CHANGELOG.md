# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

### Changed

### Fixed

## [0.4.0] - 2026-12-23

Dumps contain much of what earlier versions left out without saying so, and `rails db:schema:doctor` names most of what is still left out ([the full list](https://github.com/sebyx07/better_structure_sql/blob/main/docs/known-limits.md)). A PostgreSQL dump of plain tables, indexes and foreign keys changes by one line break at the end of the file.

### Upgrading

Step by step, from 0.3.x and from 0.2.x: [docs/upgrading.md](https://github.com/sebyx07/better_structure_sql/blob/main/docs/upgrading.md).

1. **Dump again and commit the diff.** New statements in it were always in your database. Coming from 0.2.x, load the committed schema into an empty database and dump that first (formatting only), then dump a database built by migrations (what 0.2.x had lost).
2. **Test databases created by 0.2.x:** run `RAILS_ENV=test rails db:environment:set` once for each, otherwise Rails refuses to refresh them.
3. **Configuration (breaking).** `config.schemas` accepts only `['public']` and on/off options only `true` or `false`; anything else raises. Both were ignored or misread before (`'false'` switched an option on).
4. **Patches of the gem.** Remove patches of `BetterStructureSql::Introspection` and of generators: the dump asks the adapters directly, and generators are built with `new(config, adapter)`.
5. **Code that reads the dump**, coming from 0.2.x: names are double-quoted since 0.3.0, so a regular expression that expects `posts (` finds nothing. [docs/upgrading.md](https://github.com/sebyx07/better_structure_sql/blob/main/docs/upgrading.md#code-that-reads-the-dump) has expressions that read both formats.
6. **MySQL:** the schema versions table holds 64 KB per version. Storing a larger schema raises an error that contains the migration to run.

### Added
- `rails db:schema:verify` compares the committed schema with the database, object by object. It exits 1 on a difference and 2 when it could not compare, because the database does not answer for example. Made for CI: it never writes the committed files
- `rails db:schema:diff[from,to]` compares two stored versions, or one with the database; `rails db:schema:history[object]` lists the versions that added, changed or removed an object. Both, like `verify`, flag changes that lose data, row level security policies that were changed or dropped, and row level security that was switched off or is no longer forced
- `rails db:schema:doctor` reports what a dump of your database leaves out, what stops it from loading, and settings that do not work; `STRICT=1` fails on warnings too. Every dump logs one line when the database has objects the gem cannot dump; what an `include_*` option leaves out is only in the doctor's report
- `rails db:schema:map` prints the schema as short Markdown with a diagram, for people and coding agents (`TABLES=`, `OUT=`)
- `better_structure_sql merge-driver`: a git merge driver that merges dumps object by object and column by column. Branches that each add a table and a migration merge without a conflict; what may not fit together, such as an index on a column the other branch dropped, is one. Use it with a single file: in a directory git merges every file on its own. See [the guide](https://github.com/sebyx07/better_structure_sql/blob/main/docs/guides/large-schemas.md)
- `config.file_layout = :per_object` writes one file per table, view or function, so a change touches only the files of the objects that changed
- `db:schema:dump_better:<name>` and `db:schema:load_better:<name>` for applications with several databases; `db:schema:versions FORMAT=json`
- `ActiveSupport::Notifications` events `dump`, `load` and `store.better_structure_sql`
- `rails generate better_structure_sql:install --schema-versions`
- A running development server reloads its models when the schema at `output_path` changes
- PostgreSQL: row level security (`ENABLE`, `FORCE`, policies), rewrite rules, aggregates, collations, text search dictionaries and configurations, extended statistics
- PostgreSQL: column defaults of views; access method, storage parameters and column settings of materialized views
- PostgreSQL: comments on types, multirange types, attributes, domains, constraints, aggregates, sequences and triggers
- PostgreSQL: column storage, compression, statistics targets and `n_distinct`; replica identity, `CLUSTER ON`, `toast.*` parameters, access methods, typed tables; named, `NOT VALID` and `NO INHERIT` not-null constraints
- MySQL and MariaDB: events, partitions, table options, invisible columns, SRIDs and all index options. MariaDB: sequences, packages, system-versioned tables, periods, `IGNORED` and `VECTOR` indexes
- SQLite: virtual tables (FTS5, FTS3/4, R-Tree), without their shadow tables
- Web UI: compare two versions, history of an object, line numbers, colours, outline with filter, links to a line

### Changed
- **BREAKING**: `config.schemas` and on/off options are validated (see Upgrading). Configuration errors name the option, the valid values and the value given
- **BREAKING**: removed without replacement, because the gem no longer uses them: `config.postgresql` and the adapter configuration classes (`PostgresqlConfig`, `MysqlConfig`, `SqliteConfig`), `Formatter`, `Generators::PragmaGenerator`, `Registry.clear_cache!`, `BetterStructureSql.configured?`, `major_version` and `minor_version`, `PgVersion.parse_version`, `SchemaVersions.calculate_hash_from_file`, `calculate_hash_from_directory` and `read_and_hash_content`, `ZipGenerator.create_from_directory`. `SchemaVersions.cleanup!` takes `config:` instead of a connection; `latest_hash`, `hash_exists?`, `find_by_hash` and `store` no longer accept one, which they ignored
- **BREAKING**: `Introspection` on MySQL: columns have the complete `:type` and no longer `:data_type`, `:column_type`, `:extra`, `:length`, `:precision` and `:scale`, `:charset` and `:collation` are `nil` when a column has those of its table, indexes no longer have `:type`, and triggers have `:table_name` instead of `:table`, as on the other databases. On PostgreSQL, the `:indexes` of a materialized view are hashes instead of SQL strings
- **BREAKING**: `config.include_rules` works and is `true` by default. It was `false` and did nothing
- `db:schema:restore` refuses a stored version that does not match its hash, before it purges the database; a ZIP archive holds at most 65,534 files
- **BREAKING**: the installer turns on `replace_default_dump` and `replace_default_load`, and creates the versions table only with `--schema-versions` (`--skip-migration` is gone). Existing initializers are not touched
- **BREAKING**: a load that fails raises `SchemaLoader::LoadError` with file, line and statement, instead of `ActiveRecord::StatementInvalid`, which is its `cause`. It is rolled back: on SQLite all but the PRAGMAs the dump starts with, up to 500 statements on PostgreSQL. A schema with `CREATE INDEX CONCURRENTLY`, which the gem never writes, cannot be loaded any more
- **BREAKING**: a load refuses a database that already has tables of the schema. `CREATE TABLE IF NOT EXISTS` left them as they were, and their migrations were recorded as run
- A dump deletes only files the gem wrote, and does not rewrite files that did not change. Hand-written SQL files in a schema directory are kept, except under the names of the gem: `_header.sql` and six digits (`000001.sql`). With `file_layout = :per_object`, a dump that needs the name of a hand-written file stops with an error and writes nothing
- PostgreSQL: a dump reads one read-only snapshot, and the application's `statement_timeout` does not apply to it. It fails when row level security hides `schema_migrations` rows from the dumping role; those versions were left out before
- Files in every numbered directory are loaded, `30_custom/` for example. Directories from `30_` on were skipped before
- PostgreSQL: a materialized view whose query fails on empty tables, for example a division by `count(*)`, no longer stops a load. It is created without rows, with a warning
- MySQL: comments are written inside `CREATE TABLE` and `CREATE INDEX`
- PostgreSQL: invalid indexes left by a failed `CREATE INDEX CONCURRENTLY` are not dumped
- Tasks exit 1 with a message when they cannot do what was asked; objects that depend on each other in a cycle are named in a log warning
- Web UI: no Bootstrap and no CDN, light and dark theme, its own Content-Security-Policy; downloads are named `schema_version_<id>.sql` or `.rb`
- Documentation and website rewritten: upgrade steps, known limits, drift check, large schemas

### Fixed

Loss of data or settings:
- `maintain_test_schema!` with a schema directory and both `replace_default_*` options off emptied the connected database in any environment, for example when a test helper ran with `RAILS_ENV=development`. It touches only the test database now, and refuses one that Rails recorded as belonging to another environment
- `DatabaseTasks.structure_load` loaded a schema into the connected database instead of the one it was given
- `db:schema:load_better` with a Ruby schema and several databases loaded it into every database and dropped tables of the same name there
- `config.active_record` settings made in the application's initializers were ignored as soon as the gem was in the Gemfile
- `replace_default_dump` left databases that only have a Ruby schema file (Solid Cache, Solid Queue, Solid Cable) empty
- `db:schema:cleanup` with a negative `schema_versions_limit` deleted every version, and servers that stored a version at the same time pushed older ones out
- A server whose clock is behind deleted the schema version it had just stored, and compared the next schema with the wrong one
- MySQL without strict mode: a schema version larger than its column was cut and reported as stored
- `SchemaVersions.restore` into another database left the application connected to that database
- `db:schema:dump_better` overwrote `schema.rb` with SQL when `output_path` ends in `.rb`

Dumps that did not load:
- PostgreSQL: defaults, checks, generated columns, partition keys and indexes that call a function which needs a table; tables and types that use another table's row type; a partition or an inheritance child whose own default needs a table; inheritance children whose parents disagree about a column; extensions that require one another; materialized views that need a view or table only through a function; defaults that name a table as `'name'::regclass`; `NOT VALID` domain checks; triggers on foreign tables; dumps with an `include_*` toggle off that still commented on the objects left out
- PostgreSQL: a default of a view whose function reads that view, and a column default that uses the sequence of another table's identity column
- With `include_views = false`: rules and triggers of the views that were left out
- PostgreSQL: indexes of a partitioned table on an expression, after a column in it was renamed
- PostgreSQL: an identity column whose sequence has another type than the column
- PostgreSQL: collations of another encoding, which `pg_import_system_collations` adds
- PostgreSQL: an extension in a schema named like the database role; the tables were created in that schema instead of `public`
- PostgreSQL: a single file with thousands of tables ("out of shared memory")
- PostgreSQL: foreign keys with `ON DELETE SET NULL (column)` on a partitioned table whose partitions number their columns differently
- MySQL: keys of an `AUTO_INCREMENT` column outside the primary key, foreign keys to columns without a unique key, zero date defaults, spatial indexes, a `;` at the end of a line inside a string
- MySQL: a view whose table was dropped stopped the load, and a view with a column list stopped the dump. Broken views are left out with a warning
- SQLite: views with a column list, comments inside `CREATE` statements, tables whose name starts with "sqlite"

Dumps that lost or changed something:
- PostgreSQL: a second `UNIQUE` or `EXCLUDE` constraint over the same columns disappeared when the dump was loaded; next to a primary key, the primary key took its name
- PostgreSQL: `INCLUDE`, `WITH` and `DEFERRABLE` of primary and unique keys; what a partition has of its own (keys, defaults, `NOT NULL`, column order, names); collations of domains and composite types; unlogged sequences; extensions in `pg_catalog`; triggers you added to a table of an extension
- PostgreSQL: the identity of a column in a table created with `CREATE TABLE ... OF type`
- PostgreSQL: expressions that changed their text after a reload (`IN` lists, `BETWEEN`, negative constants), and overloads whose order depended on the collation of the database
- PostgreSQL: an inheritance child lost its `CHECK` when its parent dropped the column
- PostgreSQL: an ordinary column that an inheritance child has and its parent generates became a generated one on load. No statement creates such a table: the dump stops and names the column
- PostgreSQL: dumps depended on the session: `schema_search_path`, role settings, time zone, client encoding
- PostgreSQL: a comment on a function or procedure named like a built-in one (`public.lower`) went to the built-in object, or did not load
- Line breaks inside string literals gained spaces with every dump; blank lines and trailing spaces inside function bodies, strings and views were removed
- MySQL and MariaDB: `TIMESTAMP` defaults no longer move between time zones, and emoji in `CHECK` constraints and generated columns are kept. Table options that can hold a password are left out of the dump
- MySQL: column comments, `SQL SECURITY INVOKER`, `ALGORITHM`, the `sql_mode` and collation code was created under, binary defaults, prefix lengths of primary keys, foreign keys to another database
- MySQL and MariaDB: views and the headers of triggers named the database they were dumped from, so a load into another one failed or read the first one
- MySQL: a comment at the end of a body swallowed the next statement
- SQLite: firing order of triggers, `auto_vacuum`

Other:
- Several databases: identifiers are quoted for the database being dumped, `config.adapter` is honoured by the dump and applies to the primary database only
- MySQL: a dump loads the same whatever the connection's `sql_mode`, `encoding` and `collation` are
- A file that ends within a comment is refused, because it may be cut off
- Web UI: a large download was held in memory as a whole, and a version deleted while it was read was sent as an empty file
- `db:schema:restore` emptied the database and then failed for multi-file versions of earlier releases whose files lack a final `;`. It loads the archive now. One that is damaged, missing or not certainly the stored text is refused before the database is touched, and so is a PostgreSQL role that may drop the database but not create it again
- `db:schema:store` skipped when the latest version had the right hash but damaged content or a damaged archive, and servers that stored at the same time could store one schema twice. A dump during the store could leave a version whose text and archive differ. A version that a restore would refuse is not stored, and the ones before it are kept
- `rails destroy better_structure_sql:install` deleted an initializer that was edited or written by hand
- rubyzip 2.0.0 is no longer accepted: it cannot write the archives of stored versions
- MySQL: a dump with many `CHECK` constraints took minutes
- A load puts back everything it changes in the application's connection: `search_path`, the role and settings such as `app.tenant` on PostgreSQL, PRAGMAs such as `foreign_keys` on SQLite, every variable set with `SET` on MySQL
- PostgreSQL: a load is not cancelled by the `statement_timeout` of the application, keeps every character over a connection with `encoding: latin1`, creates tables as heap whatever `default_table_access_method` is, and extensions in `public` whatever `schema_search_path` is
- SQLite: a failed load inside a transaction of the caller is undone
- Two dumps into the same directory at the same time crashed, or left a mixture of both
- Dumping no longer fails on long chains of dependent objects, and reads the catalog with a constant number of queries on PostgreSQL and SQLite
- The gem works in applications that set `config.active_record.permanent_connection_checkout` to `:disallowed`
- The initializer ran twice; the web UI failed in `api_only` applications and took minutes to download a large version; the single file, `_header.sql` and `_manifest.json` end with a newline, and a schema without tables gets no empty `-- Tables` heading

## [0.3.1] - 2026-12-21

### Fixed
- PostgreSQL: preserve table trigger firing modes (`ENABLE ALWAYS`, `ENABLE REPLICA`, and `DISABLE`) in single-file and multi-file dumps. Independent partition-clone modes are preserved without recreating clones, using catalog dependencies and schema-qualified mode statements. Origin-enabled trigger SQL is unchanged.
- PostgreSQL: standalone varchar literal `IN`-list table `CHECK` constraints matching the supported pattern now dump in a replay-stable form. Affected dumps have a one-time SQL text change, with no change in constraint behavior.

## [0.3.0] - 2026-11-23

### Upgrading

1. **Web UI access (breaking).** Outside development and test the engine now answers `403 Forbidden` until access control is declared. In `config/initializers/better_structure_sql.rb` add one of:
   - `BetterStructureSql::Engine.authentication_handled_by_routes!` when the routes that mount the engine already restrict access (Devise `authenticate`, a `constraints` block);
   - `BetterStructureSql::Engine.authenticate_with { |controller| ... }` returning truthy to allow the request.

   An override of `authenticate_access!` keeps working. A separate `before_action` added through `class_eval` needs one of the two calls as well. See [docs/features/web-ui.md](docs/features/web-ui.md).
2. **Ruby and Rails (breaking).** The minimum versions were raised: see `required_ruby_version` and the `rails` dependency in [`better_structure_sql.gemspec`](better_structure_sql.gemspec).
3. **Dump again and commit the diff.** Output changed format once on every database (see Changed), and multi-file dumps are re-chunked.
4. **MySQL and MariaDB: load through the gem.** Set `config.replace_default_load = true` or use `rails db:schema:load_better`. Rails' own `structure.sql` load pipes the file through the `mysql` client, which needs `DELIMITER` directives the dump does not contain.
5. **`Dumper#dump` with schema versions enabled** now stores a version and raises if it cannot. Migrate the versions table, or call `dump(store_version: false)`.
6. **`db:schema:restore` replaces the schema (breaking).** It purges the database before loading the stored version: every table and all data are dropped, the stored schema versions included. It needs `CONFIRM=1` (`CONFIRM=1 rails db:schema:restore[5]`) and runs Rails' protected-environment check, so production is refused unless `DISABLE_DATABASE_ENVIRONMENT_CHECK=1` is set. Scripts that call the task must pass `CONFIRM=1`, and must not expect existing objects or data to survive.

### Added
- PostgreSQL: partitioned tables (`PARTITION BY`, `PARTITION OF ... FOR VALUES`), identity columns, generated columns, range types, exclusion constraints, procedures, view options, column collations, `OWNED BY` for serial sequences
- PostgreSQL: composite, `MATCH FULL`, `DEFERRABLE` and `NOT VALID` foreign keys; `NOT VALID` check constraints; domains with defaults, `NOT NULL` and every check
- PostgreSQL: views are written in dependency order
- PostgreSQL: table inheritance (`INHERITS`, with only the child's own columns and constraints; parents are written first), `UNLOGGED` tables, table storage parameters (`WITH (fillfactor=70)`), comments on procedures
- MySQL: views are written in dependency order (`information_schema.VIEW_TABLE_USAGE` on MySQL 8.0.13+, the view definition on MariaDB)
- MySQL: the `trilogy` driver (the registry requires the gem matching the connection, `mysql2` or `trilogy`) and MariaDB servers
- MySQL: `CHECK` constraints (with `NOT ENFORCED`), `AUTO_INCREMENT`, `ON UPDATE`, expression defaults, generated columns, column collations, `ENGINE` / `COLLATE` table options
- MySQL: full index definitions: `FULLTEXT`, `SPATIAL`, prefix lengths, `DESC` key parts, functional key parts, `INVISIBLE`
- SQLite: `AUTOINCREMENT`, `WITHOUT ROWID`, `STRICT`, collations, unnamed `CHECK` constraints, table-level `UNIQUE`, composite primary keys, generated columns, partial and expression indexes
- Composite foreign keys on MySQL and SQLite (one entry per key, columns in key order)
- Integration apps: `bss:round_trip` in `integration_mysql/` and `integration_sqlite/` (dump, load into an empty database, dump again, compare dumps and the database's own DDL; `ROUND_TRIP_LAYOUT=multi_file` for the directory layout). CI runs it on MySQL and MariaDB with both drivers and on SQLite: see the `integration-*` jobs in `.github/workflows/ci.yml`
- Web UI: `BetterStructureSql::Engine.authenticate_with` and `BetterStructureSql::Engine.authentication_handled_by_routes!`
- Web UI: the version list is paginated with `?page=`
- Multiple databases: non-primary databases are dumped and loaded by the gem at the Rails path (`db/<name>_structure.sql`); `SCHEMA=` is honoured
- `SchemaVersions.store_current` accepts `config:`
- `SchemaVersions.restore(version, db_config:)` (purge, load, record), `SchemaLoader#load_and_record` (load, then record the environment and `schema_sha1` in `ar_internal_metadata`) and `SchemaLoader.schema_sha1(path)` (checksum of a schema file or directory)
- `db:schema:restore` works on MySQL and SQLite and for `rb` versions
- `llms.txt`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, issue and pull request templates

### Changed
- **BREAKING**: the web UI fails closed outside development and test (see Upgrading)
- **BREAKING**: the minimum Ruby and Rails versions were raised (see the gemspec)
- **BREAKING**: `db:schema:restore` replaces the schema: it purges the database, loads the stored version, then records the environment and `schema_sha1` in `ar_internal_metadata`. It requires `CONFIRM=1` and runs Rails' protected-environment check (production is refused unless `DISABLE_DATABASE_ENVIRONMENT_CHECK=1`). All data and the stored versions in that database are lost. Previously the task executed the version on top of the existing schema, which could not succeed on PostgreSQL (see Upgrading)
- `db:schema:store` and `SchemaVersions.store_current` never delete the multi-file directory; the `keep_directory:` argument is gone
- MySQL output format: column types and defaults are written as the server reports them (`int unsigned`, `datetime(6)`, `tinyint(1)`), views come from `SHOW CREATE VIEW` and no longer carry the database name
- SQLite output format: tables, indexes and views are the original statements from `sqlite_master`, verbatim; of the PRAGMAs only `application_id`, `auto_vacuum` and `user_version` are written, and only when non-zero
- Foreign key statements quote every identifier
- PostgreSQL output format: identifiers are always double-quoted, Rails timestamps are written as `timestamp(6)`, sequences carry `AS integer` where they are not `bigint`
- Multi-file chunking counts the blank line between objects, so files are split at slightly different points
- Multi-file dumps remove files and directories left by a previous dump, and remove `_manifest.json` when `generate_manifest` is off
- Dump files are written atomically (temporary file, then rename)
- Introspection errors raise instead of producing an empty section with a warning
- `SchemaVersions.store_current` raises `SchemaVersionError` when no dump exists; `db:schema:store` then exits 1
- `ZipGenerator.extract_to_directory` raises `ZipError` on an unsafe path or exceeded limits (counted on inflated bytes) and overwrites existing files
- `search_path` must not be blank
- Web UI: text downloads are `text/plain; charset=utf-8`, every response is `Cache-Control: no-store`, ids must be numeric, the version column is labelled "Database"
- Documentation rewritten against the code; stale planning and status documents removed

### Fixed
- PostgreSQL: enums, composites, ranges and domains are created in dependency order, and a domain whose check calls a function after that function (a composite using a later-named enum or a domain, or a domain check calling a function, no longer fails to load)
- PostgreSQL: a function whose `BEGIN ATOMIC` body uses a sequence is created after the sequence
- PostgreSQL: constraint columns and column comments whose names contain a comma or a dot are no longer split apart
- Dependency sorting is linear in the number of objects and dependencies (20,000 objects took seconds)
- SQLite: a dump containing views loads (views were written as `CREATE OR REPLACE VIEW`, which SQLite rejects)
- SQLite: the `schema_migrations` rows are dumped, so a loaded dump has no pending migrations
- MySQL: a composite foreign key is one statement instead of one per column
- MariaDB: a view whose column alias, table alias or qualifier is named like another view no longer makes that view count as a dependency, which could create the view before a view it reads
- MySQL: triggers sharing a table, timing and event keep their firing order (`ACTION_ORDER`) across a dump and load
- MySQL: loading no longer appends Rails query log tags to routine and trigger bodies
- `Dumper#dump(store_version: true)` now stores a version (deduplicated, with a ZIP in multi-file mode) instead of failing silently
- `rails db:schema:load` with `replace_default_load` records the schema checksum in `ar_internal_metadata`
- `config.active_record.maintain_test_schema = false` is respected
- `maintain_test_schema!` with a schema directory: with `replace_default_dump` or `replace_default_load` on, Rails' own refresh runs unchanged; otherwise the directory at `output_path` is loaded through Rails' `load_schema`, which records the environment and `schema_sha1`, and pending migrations are checked
- `rails db:schema:load` loads a schema directory even with `replace_default_load` off
- `db:schema:load_better` records the environment and `schema_sha1` in `ar_internal_metadata`, so a later `db:drop` no longer raises `NoEnvironmentInSchemaError`
- Web UI: the empty version list names `rails db:schema:store`
- `db:schema:cleanup` no longer calls `exit`
- The web UI displays inline content up to its 1 MB limit

## [0.2.2] - 2025-11-23

### Fixed
- Web UI now properly displays multi-file schema content for files under 1MB
- Optimized schema version show page to avoid loading ZIP archives unnecessarily
- Improved memory efficiency by explicitly selecting only needed columns
- Better error messages distinguishing "too large" from "not available" content

## [0.2.1] - 2025-11-20

### Changed
- Improved schema version web UI with content hash display (first 8 characters)
- Increased view limit for better visibility of stored schema versions

## [0.2.0] - 2025-11-20

### Added
- **Database comments support** - COMMENT ON statements for PostgreSQL and MySQL
  - Comments on tables, columns, indexes, views, functions, and triggers
  - CommentGenerator for generating COMMENT ON SQL statements
  - CommentIntrospector for querying pg_description and information_schema
  - Configurable via `include_comments` option (enabled by default)
  - 10_comments directory in multi-file output with load order after triggers
  - Full test coverage for PostgreSQL and MySQL comment introspection
- **Hash-based schema version deduplication** - Automatic duplicate detection using MD5 content hashing
  - `content_hash` column (VARCHAR 32) stores MD5 hexdigest of schema content
  - Automatic skip when schema unchanged between storage attempts
  - StoreResult value object for skip/store state communication
  - Filesystem cleanup: delete multi-file directories after ZIP storage
  - Enhanced rake task output showing skip reason or stored confirmation with hash
  - `db:schema:versions` task now displays first 8 characters of content hash
  - Content size and line count automatic tracking
  - Streaming file reads (4MB chunks) for memory-efficient hash calculation
  - Integration with retention management (cleanup only on actual storage)
  - 29 new tests for deduplication workflow (all 355 tests passing)

### Changed
- **BREAKING**: Schema versions table requires `content_hash` column
  - Run `rails generate better_structure_sql:migration` to add column
  - Existing versions backfilled with calculated MD5 hash during migration
- `SchemaVersions.store_current` now returns `StoreResult` instead of `SchemaVersion`
  - Use `result.stored?` or `result.skipped?` to check operation type
  - Access version via `result.version` when stored
- `SchemaVersions.store` now requires `content_hash:` parameter
- `SchemaVersion.latest` changed from scope to class method (returns record, not Relation)
- Multi-file directories automatically cleaned up after ZIP archive creation
- Integration apps configured to use multi-file schema dumps by default
- Migration numbering scheme changed to support comments directory (20 directories)

### Fixed
- MySQL compatibility: Removed IF NOT EXISTS from index and type creation
- Hash calculation now excludes manifest.json to avoid circular dependencies
- FileWriter properly maps comments directory to correct load order
- CodeBlock component supports both code prop and children for flexibility

## [0.1.0] - 2025-11-20

### Added
- Initial Phase 1 implementation with core PostgreSQL support
- Phase 2 schema versioning with retention management
- Phase 3 advanced PostgreSQL features (views, functions, triggers, partitioned tables)
- Phase 4 multi-file schema output with ZIP storage
- Multi-database adapter support (PostgreSQL, MySQL, SQLite)
- Rails Engine with Web UI for browsing schema versions
- Docker development environment with integration apps
- GitHub Pages React documentation site
- Core introspection for PostgreSQL, MySQL, and SQLite metadata
- Table, index, foreign key, and extension generators
- Configuration system with validation and feature toggles
- Rails Railtie integration with rake tasks
- Comprehensive test coverage (unit, integration, comparison tests)
- Clean, deterministic SQL formatting
- Support for schema.rb and structure.sql formats
- Directory-based multi-file dumps with 500 LOC chunking
- Manifest-driven schema loading with dependency ordering
- ZIP archive storage for multi-file schemas in database
- Web UI with Bootstrap 5 for viewing and downloading schemas
- Authentication patterns for securing engine routes
- MySQL stored procedures and triggers support
- SQLite PRAGMA settings and inline foreign keys
- Comprehensive documentation with database-specific guides
