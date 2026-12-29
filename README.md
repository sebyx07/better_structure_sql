# BetterStructureSql

[![CI](https://github.com/sebyx07/better_structure_sql/actions/workflows/ci.yml/badge.svg)](https://github.com/sebyx07/better_structure_sql/actions/workflows/ci.yml)
[![Gem Version](https://img.shields.io/gem/v/better_structure_sql)](https://rubygems.org/gems/better_structure_sql)
[![License](https://img.shields.io/github/license/sebyx07/better_structure_sql)](LICENSE)
[![Maintained by developerz.ai](https://img.shields.io/badge/maintained%20by-developerz.ai-6f42c1)](https://developerz.ai)
[![Docs](https://img.shields.io/badge/docs-sebyx07.github.io-0a7ea4)](https://sebyx07.github.io/better_structure_sql/)

A `structure.sql` for Rails that you can read and review, and that is the same on every machine. The gem reads the database catalog over the ActiveRecord connection: no `pg_dump`, `mysqldump` or `sqlite3` binary. PostgreSQL is the primary target; MySQL, MariaDB and SQLite are supported.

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
  "id" bigserial,
  "account_id" bigint NOT NULL,
  "status" varchar NOT NULL DEFAULT 'draft'::character varying,
  "total" numeric(12,2),
  "created_at" timestamp(6) NOT NULL,
  "updated_at" timestamp(6) NOT NULL,
  PRIMARY KEY ("id")
);
```

Two tables, `accounts` and `invoices`, are more than 130 lines the first way and 36 the second. Both files in full: [`pg_dump.sql`](site/src/samples/pg_dump.sql), [`better_structure_sql.sql`](site/src/samples/better_structure_sql.sql).

## Why

| With Rails' own `structure.sql` | With this gem |
|---|---|
| Needs the database client on every developer machine and in CI, at least as new as the server | Pure Ruby over the connection the app already has |
| The dump follows the client: `pg_dump` 17 writes `SET transaction_timeout = 0`, which PostgreSQL 16 and older reject on load | Same schema, same bytes on every machine. Between major versions of the server only [a few spellings](docs/known-limits.md#between-server-versions) differ |
| Two branches that each have a migration conflict every time | They do here too, but a [merge driver](docs/guides/large-schemas.md) can merge the file, table by table |
| An outdated dump is noticed when it breaks someone | [`db:schema:verify`](docs/guides/drift-check.md) fails CI and prints what differs |
| No record of what the schema was at a deploy | Optional [schema versions](docs/schema_versions.md) in the database, with a web UI |

Every dump format change is held to one test: dump, load into an empty database, dump again. Both dumps must be byte-identical and both databases must report the same catalog.

## Install

```bash
bundle add better_structure_sql
rails generate better_structure_sql:install
rails db:migrate
```

`db/structure.sql` is now written and loaded by this gem: `db:migrate`, `db:schema:dump`, `db:schema:load`, `db:prepare` and the test database all use it. The database driver is the one in your application's Gemfile. What to check and commit, and how to try it next to your current dump first: [Getting started](docs/installation.md).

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
├── 05_tables/ar_internal_metadata.sql
├── 05_tables/posts.sql
├── 05_tables/schema_migrations.sql
├── 05_tables/users.sql
├── 06_indexes/posts.sql
├── 07_foreign_keys/posts.sql
├── 08_views/published_posts.sql
└── 20_migrations/schema_migrations.sql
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

Every task and its exit status: [Tasks, Ruby API and events](docs/usage.md).

## What a dump contains

- **PostgreSQL:** tables, partitions, indexes, constraints, views, materialized views, functions, triggers, types, domains, sequences, extensions, rules, row level security, comments and more
- **MySQL, MariaDB:** tables, partitions, indexes, constraints, views, functions, procedures, triggers, events
- **SQLite:** tables, virtual tables, indexes, constraints, views, triggers

And on each the applied migrations. All of it is round-trip tested, on the servers listed in [`ci.yml`](.github/workflows/ci.yml). The details: [What is dumped](docs/features/multi-database.md). Only the PostgreSQL schema `public` is dumped, and grants never are: [Known limits](docs/known-limits.md).

## Schema versions and web UI

Store the schema in the database at each deploy, so that everyone can read what production looks like without access to it. Off by default:

```bash
rails generate better_structure_sql:install --schema-versions
rails db:migrate
rails db:schema:dump_better db:schema:store   # at each deploy; stores nothing when the schema did not change
```

A mountable web UI lists the versions, compares two of them object by object and marks changes that lose data. It shows your whole schema, so outside development and test it answers `403 Forbidden` until you say [who may enter](docs/features/web-ui.md#access-control). Details: [Schema versions](docs/schema_versions.md).

## Documentation

The same pages, with a search: <https://sebyx07.github.io/better_structure_sql/>

| Topic | Page |
|---|---|
| Start | [Getting started](docs/installation.md), [From schema.rb](docs/migration-guides/from-schema-rb-to-structure-sql.md), [Compared with pg_dump and schema.rb](docs/compare.md) |
| Upgrade | [Upgrading](docs/upgrading.md), [Changelog](CHANGELOG.md), [Versioning](docs/versioning.md) |
| Look up | [Configuration](docs/configuration.md), [Tasks, Ruby API and events](docs/usage.md), [What is dumped](docs/features/multi-database.md), [Known limits](docs/known-limits.md), [Troubleshooting](docs/troubleshooting.md) |
| Work in a team | [Drift check in CI](docs/guides/drift-check.md), [Large schemas and merge conflicts](docs/guides/large-schemas.md), [Directory output](docs/features/multi-file-output.md) |
| Stored versions | [Schema versions](docs/schema_versions.md), [Web UI](docs/features/web-ui.md) |
| Coding agents | [llms.txt](llms.txt): everything on one page |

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
