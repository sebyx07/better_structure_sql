# Docs

The index of this directory. Add a line when you add a page. The agent brain is the root
[`CLAUDE.md`](../CLAUDE.md); the commands are `bin/setup`, `bin/dev`, `bin/check` and `bin/stop`.

## Intent

| Page | What it holds |
|---|---|
| [`docs/idea/direction.md`](idea/direction.md) | What the product is for, what "better" means here, what is out of bounds (a draft for the owner) |
| [`docs/idea/overview.md`](idea/overview.md) | What better_structure_sql is and who uses it |
| [`docs/idea/principles.md`](idea/principles.md) | Why the invariants exist |
| [`docs/idea/stack.md`](idea/stack.md) | Languages, test, lint and build tools |
| [`docs/idea/data-model.md`](idea/data-model.md) | The schema versions table and the dump layout |
| [`docs/idea/deployment.md`](idea/deployment.md) | How the gem and the docs site ship |
| [`docs/standards/README.md`](standards/README.md) | The rules a change follows, and the check that enforces each |

## Guides for users

| Page | What it holds |
|---|---|
| [`docs/installation.md`](installation.md) | Install, try it without touching Rails' tasks, databases |
| [`docs/migration-guides/from-schema-rb-to-structure-sql.md`](migration-guides/from-schema-rb-to-structure-sql.md) | Moving an app from `schema.rb` |
| [`docs/upgrading.md`](upgrading.md) | What the next dump changes once, breaking changes |
| [`docs/guides/drift-check.md`](guides/drift-check.md) | `db:schema:verify` in CI, with a GitHub Actions job |
| [`docs/guides/large-schemas.md`](guides/large-schemas.md) | One file per object, the git merge driver |

## Reference for users

| Page | What it holds |
|---|---|
| [`docs/configuration.md`](configuration.md) | Every option and its default |
| [`docs/usage.md`](usage.md) | Tasks, doctor, map, load errors, Ruby API, events, errors |
| [`docs/features/multi-file-output.md`](features/multi-file-output.md) | Directories, the two file layouts, loading |
| [`docs/features/multi-database.md`](features/multi-database.md) | What is dumped from PostgreSQL, MySQL, MariaDB and SQLite |
| [`docs/known-limits.md`](known-limits.md) | What is left out on purpose, and the cases that do not work |
| [`docs/schema_versions.md`](schema_versions.md) | Storing, comparing, restoring and pruning schema versions |
| [`docs/features/web-ui.md`](features/web-ui.md) | Mounting the engine, access control, compare and history pages |

## Internals

| Page | What it holds |
|---|---|
| [`docs/architecture.md`](architecture.md) | How a dump is produced, and which file owns each step |
| [`docs/testing.md`](testing.md) | Running and writing the specs |

Also: [`README.md`](../README.md), [`llms.txt`](../llms.txt) and the
[docs site](https://sebyx07.github.io/better_structure_sql/) for users;
[`CONTRIBUTING.md`](../CONTRIBUTING.md) and [`RELEASE.md`](../RELEASE.md) for contributors.
