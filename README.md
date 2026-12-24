# BetterStructureSql

[![CI](https://github.com/sebyx07/better_structure_sql/actions/workflows/ci.yml/badge.svg)](https://github.com/sebyx07/better_structure_sql/actions/workflows/ci.yml)
[![Gem Version](https://img.shields.io/gem/v/better_structure_sql)](https://rubygems.org/gems/better_structure_sql)
[![License](https://img.shields.io/github/license/sebyx07/better_structure_sql)](LICENSE)
[![Maintained by developerz.ai](https://img.shields.io/badge/maintained%20by-developerz.ai-6f42c1)](https://developerz.ai)
[![Docs](https://img.shields.io/badge/docs-sebyx07.github.io-0a7ea4)](https://sebyx07.github.io/better_structure_sql/)

A `structure.sql` for Rails that you can read, review and merge. The gem reads the database catalog over the ActiveRecord connection and writes the same SQL on every machine: no `pg_dump`, `mysqldump` or `sqlite3` binary. PostgreSQL is the primary target; MySQL, MariaDB and SQLite are supported.

**Before**, what Rails 8.1 writes with `pg_dump` 17. The `invoices` table alone is spread over seven statements, with those of the other tables in between:

```sql
SET transaction_timeout = 0;
-- ... 12 more settings

--
-- Name: invoices; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.invoices (
    id bigint NOT NULL,
    account_id bigint NOT NULL,
    status character varying DEFAULT 'draft'::character varying NOT NULL,
    total numeric(12,2),
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);

-- ... CREATE SEQUENCE and OWNED BY

--
-- Name: invoices id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invoices ALTER COLUMN id SET DEFAULT nextval('public.invoices_id_seq'::regclass);

--
-- Name: invoices invoices_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invoices
    ADD CONSTRAINT invoices_pkey PRIMARY KEY (id);

-- ... the index and the foreign key, each under a comment of its own
```

**After**, what this gem writes:

```sql
CREATE TABLE IF NOT EXISTS "invoices" (
  "id" bigint NOT NULL DEFAULT nextval('invoices_id_seq'::regclass),
  "account_id" bigint NOT NULL,
  "status" varchar NOT NULL DEFAULT 'draft'::character varying,
  "total" numeric(12,2),
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id")
);
```

Two tables, `accounts` and `invoices`, are more than 130 lines the first way and 50 the second. Both files in full: [`pg_dump.sql`](site/src/samples/pg_dump.sql), [`better_structure_sql.sql`](site/src/samples/better_structure_sql.sql).

## Why

| With Rails' own `structure.sql` | With this gem |
|---|---|
| Needs the database client on every developer machine and in CI, at least as new as the server | Pure Ruby over the connection the app already has |
| The dump follows the client: `pg_dump` 17 writes `SET transaction_timeout = 0`, which PostgreSQL 16 and older reject on load | Same schema, same bytes on every machine. Between major versions of the server only [a few spellings](docs/known-limits.md#between-server-versions) differ |
| Two branches that each add a migration conflict in the file | [One file per table, or a merge driver](docs/guides/large-schemas.md) that merges the single file object by object |
| An outdated dump is noticed when it breaks someone | [`db:schema:verify`](docs/guides/drift-check.md) fails CI and prints what differs |
| No record of what the schema was at a deploy | Optional [schema versions](docs/schema_versions.md) in the database, with a web UI |

Every dump format change is held to one test: dump, load into an empty database, dump again. Both dumps must be byte-identical and both databases must report the same catalog.

## Install

```bash
bundle add better_structure_sql
rails generate better_structure_sql:install
rails db:migrate
```

`db/structure.sql` is now written and loaded by this gem: `db:migrate`, `db:schema:dump`, `db:schema:load`, `db:prepare` and the test database all use it. MySQL needs `mysql2` or `trilogy` and SQLite needs `sqlite3` in your Gemfile. To try it next to your current dump first, or to come from `schema.rb`: [Installation](docs/installation.md).

## One file or a directory

```ruby
# config/initializers/better_structure_sql.rb
BetterStructureSql.configure do |config|
  config.output_path = 'db/structure.sql'  # one file
  # config.output_path = 'db/schema'       # a directory: files of about 500 lines
  # config.file_layout = :per_object       # a directory: one file per table, view, function
end
```

```
db/schema/
├── _header.sql
├── _manifest.json
├── 02_types/post_status.sql
├── 04_sequences/posts_id_seq.sql
├── 04_sequences/users_id_seq.sql
├── 05_tables/ar_internal_metadata.sql
├── 05_tables/posts.sql
├── 05_tables/schema_migrations.sql
├── 05_tables/users.sql
├── 06_indexes/posts.sql
├── 07_foreign_keys/posts.sql
├── 08_views/published_posts.sql
└── 20_migrations/000001.sql
```

The number is the load order. Details: [Multi-file output](docs/features/multi-file-output.md). Every option: [Configuration](docs/configuration.md).

## Tasks

| Task | Does |
|---|---|
| `db:schema:verify` | Fail when the committed dump and the database differ: [CI guide](docs/guides/drift-check.md) |
| `db:schema:doctor` | Tell what a dump of your database leaves out |
| `db:schema:map` | Print the schema as one line per table, for new colleagues and coding agents |
| `db:schema:diff[3,5]`, `db:schema:history[users]` | Compare stored versions; follow one object through them |
| `db:schema:store`, `versions`, `cleanup`, `restore[ID]` | Keep schema versions in the database |
| `db:schema:dump_better`, `load_better` | Dump and load without replacing Rails' own tasks |

Details, exit statuses, Ruby API and events: [Usage](docs/usage.md).

## What a dump contains

| Object | PostgreSQL | MySQL, MariaDB | SQLite |
|---|---|---|---|
| Tables, columns, constraints, indexes, foreign keys | yes | yes | yes |
| Generated columns, partial and expression indexes | yes | yes, no partial indexes | yes |
| Partitions | yes | yes | - |
| Views, triggers | yes | yes | yes |
| Functions, procedures | yes, and aggregates | yes | - |
| Comments | yes | yes | - |
| Extensions, enum and other types, domains, materialized views | yes | - | - |
| Row level security, rules, collations, text search, extended statistics | yes | - | - |
| Sequences | yes | MariaDB | - |
| Scheduled events | - | yes | - |
| Virtual tables (FTS5, R-Tree) | - | - | yes |
| Applied migrations | yes | yes | yes |

A dash means that the database has no such object, or keeps it inside the table. Everything in this table is round-trip tested, on the servers listed in [`ci.yml`](.github/workflows/ci.yml). The details per database: [Database adapters](docs/features/multi-database.md).

Only the PostgreSQL schema `public` is dumped, and grants never are: [Known limits](docs/known-limits.md).

## Schema versions and web UI

Store the schema in the database whenever it changes, so that everyone can read what production looks like without access to it. Off by default:

```bash
rails generate better_structure_sql:install --schema-versions
rails db:migrate
rails db:schema:store        # after each deploy; does nothing when the schema did not change
```

```ruby
# config/routes.rb
authenticate :user, ->(user) { user.admin? } do
  mount BetterStructureSql::Engine, at: '/schema_versions'
end

# config/initializers/better_structure_sql.rb
BetterStructureSql::Engine.authentication_handled_by_routes!
```

The web UI lists versions, compares two of them object by object and marks changes that lose data. It shows your whole schema, so outside development and test it answers `403 Forbidden` until you say how access is controlled. Details: [Schema versions](docs/schema_versions.md), [Web UI](docs/features/web-ui.md).

## Documentation

| Topic | Page |
|---|---|
| Install, or move from `schema.rb` | [Installation](docs/installation.md), [From schema.rb](docs/migration-guides/from-schema-rb-to-structure-sql.md) |
| Upgrade | [Upgrading](docs/upgrading.md), [CHANGELOG](CHANGELOG.md) |
| Options, tasks, Ruby API, events | [Configuration](docs/configuration.md), [Usage](docs/usage.md) |
| Drift check in CI | [Guide](docs/guides/drift-check.md) |
| Large schemas and merge conflicts | [Guide](docs/guides/large-schemas.md) |
| What each database dumps, and what is left out | [Database adapters](docs/features/multi-database.md), [Known limits](docs/known-limits.md) |
| Stored versions, web UI | [Schema versions](docs/schema_versions.md), [Web UI](docs/features/web-ui.md) |
| Tutorials | <https://sebyx07.github.io/better_structure_sql/> |
| Everything on one page, for coding agents | [llms.txt](llms.txt) |

Your app's coding agent should know the dump is generated. Paste this into its `CLAUDE.md` or `AGENTS.md`:

```markdown
## Schema dumps
`db/structure.sql` (or `db/schema/`) is generated by the better_structure_sql gem; never edit it by hand.
Before changing its configuration read https://github.com/sebyx07/better_structure_sql/blob/main/llms.txt
```

## Development

```bash
bin/setup   # install dependencies and prepare the test database
bin/check   # the gate CI runs: tests and linters
bin/dev     # start the integration app
```

Pull requests: [CONTRIBUTING.md](CONTRIBUTING.md). Working on the code: [CLAUDE.md](CLAUDE.md), [Architecture](docs/architecture.md), [Testing](docs/testing.md). Vulnerabilities: [SECURITY.md](SECURITY.md), privately.

This project is maintained by [developerz.ai](https://developerz.ai): its agent triages issues, reviews every pull request, and merges its own and the dependency bots' when CI is green; a maintainer merges the rest. The policy is in [`.dz/maintainer/maintainer.yml`](.dz/maintainer/maintainer.yml). Breaking changes stay with the owner.

## License

MIT. See [LICENSE](LICENSE).
