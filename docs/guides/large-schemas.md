# Large schemas and merge conflicts

Two problems of a `structure.sql` in a team: a file of thousands of lines that nobody can review, and a conflict in it whenever two branches both have a migration. Three settings help. The second needs the first; the merge driver works with a single file and with a directory.

| Setting | Solves |
|---|---|
| `output_path = 'db/schema'` | A directory instead of one long file |
| `file_layout = :per_object` | One file per table, view and function: a review shows which objects changed, and `git log` shows the history of one |
| The merge driver | Conflicts between changes that have nothing to do with each other |

## One file per object

```ruby
BetterStructureSql.configure do |config|
  config.output_path = 'db/schema'
  config.file_layout = :per_object
end
```

Dump once and commit the result on its own, so that the renames do not hide in another change. Coming from a single file: `git rm db/structure.sql` in the same commit. The layout is described in [Multi-file output](../features/multi-file-output.md#layout-one-file-per-object).

## The merge driver

Git merges text by lines, and in a schema dump unrelated changes sit on neighbouring lines: both branches append a version to `schema_migrations`, and two new tables next to each other in the alphabet land in the same place. The gem has a [merge driver](https://git-scm.com/docs/gitattributes#_defining_a_custom_merge_driver) that merges by object. Two new tables, two new columns of one table, an index and a view, or two new migration versions are not a conflict. [What is one](#what-is-a-conflict) is listed below.

1. Commit a `.gitattributes`:

   ```
   db/structure.sql merge=schema
   ```

   For a schema directory read [below](#in-a-schema-directory) first.

2. Every clone registers the driver once. Put it in `bin/setup`:

   ```bash
   git config merge.schema.name "schema dump, object by object"
   git config merge.schema.driver 'bundle exec better_structure_sql merge-driver %O %A %B %P || { test $? -eq 100 && exit 1; exit 129; }'
   ```

It runs on `git merge`, `git rebase`, `git cherry-pick` and `git stash pop`, without a database and without loading Rails. A clone that did not register it merges by lines, as before.

The end of the line matters. Git takes the exit status 1 for a conflict, and that is also the status of Bundler when a gem is not installed and of a version manager when the Ruby is not: git would report a conflict and leave your side in the file, without a marker. So the driver has a status of its own for a conflict, 100, and every other failure stops the merge.

GitHub does not run merge drivers. It may still report a conflict in the pull request: merge or rebase the branch locally, and push the result.

### What is a conflict

A merge without a conflict has to be the dump of a database that ran the migrations of both branches. The driver only reads the three versions of the file, so it goes by names, and what it is not sure about is a conflict:

- Both branches changed the same column, constraint, index, view or function, in different ways.
- One branch dropped, renamed or changed something, and the other one added or changed a statement with that name in it: an index on a dropped column, a view that reads a changed view, a foreign key to a renamed table. Additions rarely count: a new column only for views, rules, functions, triggers, events and policies that name it, a new function only when there is one of that name already, on MySQL a new index only for foreign keys, a new label of an enum for nothing. Another default or `NOT NULL` only counts for tables and foreign keys, another body of a PostgreSQL function for nothing.
- An object may be another one under a new name, and the other branch renamed, dropped or, when its old name is taken again, used that one.
- Both branches added different things of one name, or two primary keys to one table.
- Both branches changed who sees the rows of one table: its policies, its row level security, or a function, view, generated column or guarded table that a policy uses. Together they may show more than either of them.
- Each branch dropped another one of two indexes on the same columns, on MySQL on the same first column. A foreign key may need one of them.
- Both branches changed tables of one inheritance tree. Two new partitions of one table are the common case: they may overlap.
- A statement would end up before one it names, or both branches changed the order of the statements.
- Only one branch has the line breaks of Windows in the file. Set `* text=auto` in `.gitattributes`, and both have the same.
- One branch added a column to a table whose columns the other one put into another order.
- What is not part of a dump: a comment you wrote between two statements, a kind of statement the driver does not know.

Names are compared by the words in them, so a statement that only looks like one of these is a conflict as well: a foreign key from `posts.email` to `users` counts as one that names `users.email`.

What is in conflict stands between conflict markers, everything else is merged, and the driver says why:

```
CONFLICT (schema): db/structure.sql: index index_users_on_email on users: the other side changed users.email
```

When the driver cannot tell the statements of a file apart, the conflict goes from the first line that differs to the last one.

### In a schema directory

Git calls the driver for one file at a time, and only for files that both branches changed. A column that one branch drops in `05_tables` and an index that the other one adds to it in `06_indexes` are two files, and both merge without a conflict. Git does that without the driver, too, but then the version list is in conflict and makes you look. So use it there only when CI has both steps of the [job in the drift check guide](drift-check.md#github-actions): it loads the schema into an empty database, which fails here, and compares it with a migrated one:

```
db/schema/**/*.sql merge=schema
db/schema/_manifest.json merge=schema
```

### What it cannot know

- **Other files.** A single file is the only layout where the driver sees the whole schema.
- **What a dump does not say.** A name that a function puts together at run time. A column that was dropped and added again with the same definition. A table that one branch changed and renamed before it gave the old name to a new one: that looks like a changed table and a new one.
- **Whether two equal changes are one.** When both branches add the same index, it is there once after the merge, although the second migration fails.

The place of a column or statement may be another one than in your database. Of two new columns yours usually comes first, whatever the order of the migrations is; in a single file the same branch comes first in every table. Views, policies, comments on columns and MySQL triggers can also change places in the next dump, which makes no difference to the schema.

## After a merge

The database is still that of one branch. Bring it up to date and dump:

```bash
rails db:migrate          # runs the other branch's migrations and writes the dump
git status --short db/    # lists nothing when the merge was right
```

If it lists files, the dump is right: commit it. This is also the simplest way out of any conflict in a dump: take either side, migrate, dump.

## Which layout to use with the driver

| Layout | What the driver sees |
|---|---|
| One file | All of the schema |
| One file per object | One table, one view or the indexes of one table, not what stands in the other files. That includes the place of a view in the load order, which is in the name of its file |
| Directory, chunked | One chunk, and not that an object moved to the next one: a table that gets new columns can push another one from `000001.sql` into `000002.sql`, and when the other branch drops exactly that one, both files can merge without a conflict and the table is back |

Use one file with the driver, or one file per object when reviews matter more and CI checks the result. In the chunked layout the line counts in `_manifest.json` can also be off after a merge, because git does not call the driver when both branches changed the file in the same way; the next dump writes them again, and nothing reads them.

In every layout, let CI compare the merged dump with the migrations: the second step of the [drift check](drift-check.md#github-actions) finds what one file at a time cannot show.

## Measured

Two related tables on PostgreSQL. One branch adds the table `coupons`, the other `credits`, each with one column and timestamps, its migration and a new dump; then git merges the branches.

| Layout | Files in conflict | With the driver |
|---|---|---|
| One file | 1 | 0 |
| Directory, chunked | 3 | 0 |
| Directory, one file per object | 1 (`20_migrations/000001.sql`) | 0 |

With the driver, the merged SQL was byte-identical to a dump of a database that has both migrations; in the chunked layout the line counts of the manifest were not. When each branch also adds a column to the same `users` table, the numbers are 1, 3 and 2 without the driver and 0 with it.

How much of a directory one new table touches, measured on the synthetic schema of 500 tables of `bin/bench` on PostgreSQL, for a table with a foreign key and an index: 7 to 20 of the 49 files in the chunked layout, the more the earlier its name comes in the alphabet, and 5 files with one file per object.

## Speed

On PostgreSQL and SQLite the number of queries of a dump does not depend on the size of the schema, so a slow network costs a large schema no more than a small one; [a spec](../../spec/integration/query_budget_spec.rb) checks it. On MySQL and MariaDB the dump asks the server once per table, view, sequence, routine, trigger and event, because `SHOW CREATE` is the only complete description.

A dump does not rewrite files whose content did not change.

No seconds are given here, because they depend on the server far more than on the gem. Measure yours: the [`dump.better_structure_sql` event](../usage.md#events) carries the duration, and [`bin/bench`](../../bin/bench) in a checkout of this repository times a synthetic schema of any size on PostgreSQL and SQLite.
