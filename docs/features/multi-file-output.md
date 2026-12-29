# Multi-file output

Give `output_path` a path without a file extension, or with a `/` at the end, and the dump becomes a directory.

```ruby
BetterStructureSql.configure do |config|
  config.output_path = 'db/schema'       # no file extension: a directory
  config.file_layout = :per_object       # one file per object; the default is :chunked
end
```

Then dump, remove the old file and commit the directory:

```bash
rails db:schema:dump_better
git rm db/structure.sql
git add db/schema config/initializers/better_structure_sql.rb
```

## Which layout

| | `:per_object` | `:chunked` |
|---|---|---|
| Files | `users.sql`, `orders.sql` | `000001.sql`, `000002.sql`, up to about 500 lines each |
| A new table | Adds files, moves none | Can move later tables into the next file |
| History of one table | `git log db/schema/05_tables/users.sql` | Mixed with its neighbours |
| Number of files | About one per table for each kind of object it has: 910 for 320 tables | Few: 27 for the same schema |

`:chunked` is the default. The install generator writes `:per_object` into the initializer of a new application, and it is the better choice when several people change or review the schema. An existing application switches with that one line, and its next dump replaces all files once. More reasons, and the price: [Large schemas](../guides/large-schemas.md#one-file-per-object). In both layouts two branches that each have a migration usually conflict, [on purpose](../guides/large-schemas.md#what-the-conflict-is-for).

## Directories

The number is the load order. Both layouts use the same directories, and a directory appears only when it has content.

| Path | Holds |
|---|---|
| `_header.sql` | Session settings: `SET ...` on PostgreSQL, `PRAGMA` on SQLite, `SET foreign_key_checks = 0` on MySQL and MariaDB |
| `_manifest.json` | See [Manifest](#manifest) |
| `01_extensions/` | Extensions; on SQLite the persistent PRAGMAs |
| `02_types/` | Collations, text search dictionaries and configurations, then enum, composite and range types and domains |
| `03_functions/` | Functions that need no table or view, and the types that need one of them |
| `04_sequences/` | Sequences, but not the ones of ordinary auto-increment keys: these are part of their table |
| `05_tables/` | Tables, each with its partitions; a function, type or view that a table needs |
| `06_indexes/` | Indexes, extended statistics, table settings; a function that an index needs. Not on MySQL and MariaDB, where indexes are part of `CREATE TABLE` |
| `07_foreign_keys/` | Foreign keys, on PostgreSQL. In the other databases they are part of `CREATE TABLE` |
| `08_views/` | Views, materialized views, and the functions and types that need a table or view |
| `09_triggers/` | Triggers, rules |
| `10_comments/` | Comments |
| `11_policies/` | Row level security |
| `12_events/` | MySQL events |
| `20_migrations/` | `INSERT INTO schema_migrations` |

## Layout: one file per object

`config.file_layout = :per_object`. A file is named after its table or object:

```
db/schema/
├── _header.sql
├── _manifest.json
├── 05_tables/
│   ├── ar_internal_metadata.sql
│   ├── orders.sql
│   ├── schema_migrations.sql
│   └── users.sql
├── 06_indexes/
│   ├── orders.sql              # every index of orders
│   └── users.sql
├── 07_foreign_keys/
│   └── orders.sql
├── 08_views/
│   ├── active_users.sql
│   └── ~1-active_admins.sql    # reads active_users, so it loads after it
└── 20_migrations/
    └── schema_migrations.sql   # the versions, one file in every layout
```

- What belongs to a table (indexes, foreign keys, triggers, comments, policies) is one file per table.
- Everything in a directory loads in byte order of the file names. `~1-`, `~2-`, ... is the depth in the dependency order of the directory. `~` sorts after letters and digits, so an object loads after everything it needs.
- A name that is not a safe file name on every platform (upper case, spaces, punctuation, longer than 100 characters) becomes a readable part plus eight characters of its digest: `Order Items` is `order_items-` followed by the digest.
- A file name depends on the object's name and its depth. Adding an unrelated table renames nothing; an object that starts to depend on another one of its directory is renamed.
- `max_lines_per_file` and `overflow_threshold` do nothing in this layout.

## Layout: chunked

`config.file_layout = :chunked`, the default. Files are `000001.sql`, `000002.sql`, ... in each directory.

- Statements are appended to a file until it reaches `max_lines_per_file` (500).
- A statement that would cross the limit still goes in the current file while the result stays within `max_lines_per_file * overflow_threshold` (1.1); otherwise it starts a new file.
- One statement is never split. One that does not fit even with the overflow gets a file of its own.
- The blank line between statements counts.
- The same schema always gives the same split. A new table can move the ones after it into the next file.

## Your own files

A dump deletes the files an earlier dump wrote and this one did not, in either layout. A file with unchanged content is not rewritten. A hand-written `.sql` file in a numbered directory is kept, and loaded: the loader executes every file there.

| Name in a directory of the dump | Belongs to |
|---|---|
| With a second dot, such as `jobs.custom.sql` | You. The gem never uses such a name |
| `_header.sql`, and six digits, such as `000007.sql` | The gem, whoever wrote the file: a dump replaces or deletes it |
| Any other name, when the first line of the file is `-- Generated by better_structure_sql. The next dump overwrites changes made here.` | The gem |
| Any other name | You. With one file per object, a dump that needs the name stops with an error and writes nothing |

SQL that is not part of the dump fits best in a directory of its own: `30_custom/` loads after everything else. The loader reads only directories whose name starts with a digit and has an underscore, in byte order of their names, so give the number two digits. `db:schema:verify` does not compare your files, because no dump contains what they do, but it lists them; schema versions store them.

Two dumps into one directory at the same time do not mix: the second one waits until the first has written its files (not on Windows).

A dump that is killed while it writes leaves the old files, or a directory that does not load and says so in `_header.sql`. The next dump repairs it.

## Manifest

`_manifest.json` names the layout, for other tools. The loader goes by file names and does not read it. It is written when `generate_manifest` is true:

```json
{
  "version": "1.0",
  "file_layout": "per_object"
}
```

## Loading

Loading works the same as with one file. The loader executes `_header.sql`, then the files of every numbered directory in name order.

Rails expects a file at the schema path. The gem makes a directory work there, whatever the `replace_default_*` options say:

| Rails step | With a directory |
|---|---|
| Schema checksum (`schema_sha1`) | Computed over all `.sql` files of the directory, yours included |
| Schema file check | Accepts a directory that contains `.sql` files |
| `structure_load` | Hands the directory to `SchemaLoader` |
| `maintain_test_schema!` | Reloads the test database when the checksum differs, then checks for pending migrations. Only `db:test:prepare` and parallel tests need the options on: [Known limits](../known-limits.md#surprises) |

## With schema versions

A multi-file version stores the concatenated text plus a ZIP of the directory. `rails db:schema:store` leaves the directory on disk untouched; see [Schema versions](../schema_versions.md#storing). The web UI offers the ZIP as a download.

## Switching back, or to the other layout

| Change | Steps |
|---|---|
| Back to one file | Change `output_path`, dump, `git rm -r db/schema`, commit the file |
| The other layout | Change `file_layout`, dump, commit. The dump removes the files of the first one |
