# Data model

The gem owns one table and one layout on disk. Everything else it handles is the host app's
schema, read as plain hashes and never stored.

| What | Described in |
|---|---|
| The table `better_structure_sql_schema_versions`: one row is one stored dump | [Schema versions](../schema_versions.md#table) |
| The dump as one file: sections in a fixed order | [Architecture](../architecture.md#section-order) |
| The dump as a directory: numbered directories, file names, manifest | [Multi-file output](../features/multi-file-output.md) |
| The hashes between adapters and generators | `BaseAdapter` in `lib/better_structure_sql/adapters/base_adapter.rb` documents their keys |

`integration/db/schema/` is a committed example of a directory.
