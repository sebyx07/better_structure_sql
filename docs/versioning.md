# Versioning

From 1.0.0 on the gem follows [Semantic Versioning](https://semver.org). This page says what that covers, and which version number a change needs. It is written for two readers: you, before you update, and whoever reviews a pull request.

## Which version a change needs

The first row that fits decides. A release takes the highest number that one of its changes needs.

| The change | Version |
|---|---|
| An application that follows the documentation has to change something: a name of the [public API](#public-api) is gone or renamed, a default or an exit status is another one, an argument is required that was not, a value is refused that was accepted | Major |
| The dump of a database changes, and the old dump was right and complete: other spelling, order, spacing or file names | Major |
| A database, Ruby or Rails version is dropped that its own maintainers still support | Major |
| The dump contains statements for objects that were left out before | Minor |
| The public API gets something new, and who does not use it notices nothing: an option, a task, an event, a payload key, a method, another accepted value | Minor |
| A database, Ruby or Rails version is dropped that has reached its end of life | Minor |
| The dump changes because the old one was wrong: it did not load, it created something else than the database had, or it differed between two runs | Patch |
| Something works as the documentation says, and did not before | Patch |
| Anything [not covered](#not-covered) | Patch |

**A major change needs the owner's decision before it is merged**, whoever wrote it. Its line in the changelog starts with `**BREAKING**`, and [Upgrading](upgrading.md) says what to do.

**Every change of the dump is named in the changelog**, a patch included: which statement changes, on which database, and for which schemas. A pull request adds its lines to [`docs/changelog/unreleased.md`](changelog/unreleased.md).

There are no deprecated aliases. What a major version removes is gone, and Upgrading names the replacement.

## Public API

| Part | Covered | Described in |
|---|---|---|
| Configuration | Names, defaults, accepted values and effect of all options | [Configuration](configuration.md) |
| Rake tasks | Names, arguments, environment variables such as `CONFIRM` and `STRICT`, exit statuses, and the keys that `db:schema:versions FORMAT=json` prints | [Usage](usage.md#rake-tasks) |
| Generators | `better_structure_sql:install` with `--schema-versions`, and `better_structure_sql:migration`: their names, options and the files they create | [Configuration](configuration.md#the-generated-initializer) |
| Executable | `better_structure_sql merge-driver`: its arguments and exit statuses | [Large schemas](guides/large-schemas.md#the-merge-driver-for-a-single-file) |
| Events | Names and payload keys | [Usage](usage.md#events) |
| Ruby API | The classes and methods on the linked pages, and the error classes | [Usage](usage.md#ruby-api), [Schema versions](schema_versions.md#ruby-api) |
| Web UI | Mounting the engine, its addresses, and the three ways to control access | [Web UI](features/web-ui.md) |
| Schema directory | Names and numbers of the directories, how files are named, which files a load reads and in which order, which files a dump may delete | [Multi-file output](features/multi-file-output.md) |
| Table of schema versions | Its name, columns and what they hold. An update within a major version works with the table you have. A new optional feature may need a migration | [Schema versions](schema_versions.md#table) |

## Dumps

- The same schema gives the same bytes with every patch release, unless the changelog names the correction.
- A dump that loads with one version of the gem loads with every later one of the same major, into the same major version of the database server.
- What differs between two major versions of a database server is on [Known limits](known-limits.md#between-server-versions). It is not a change of the gem.

After an update, `rails db:schema:verify` tells whether your dump changes.

## Not covered

These can change in any release:

- Classes and methods that the pages above do not name, whether or not Ruby lets you call them: adapters and their SQL, generators, everything marked `@api private`
- The keys of the hashes that `BetterStructureSql::Introspection` returns. They follow what the generators need. A changed or removed key is named in the changelog
- The text that tasks print, log lines and error messages. In a script use the exit status, the class of the error or the Ruby API
- What `db:schema:doctor` finds, and which labels `db:schema:diff` gives: both learn new cases
- What the merge driver takes for a conflict
- HTML, styles and texts of the web UI

## Ruby, Rails and database versions

The minimum versions of Ruby and Rails are in the [gemspec](../better_structure_sql.gemspec), the database servers in [`ci.yml`](../.github/workflows/ci.yml). Bundler does not install a release that needs a newer Ruby or Rails than yours; for database servers read the [changelog](../CHANGELOG.md).
