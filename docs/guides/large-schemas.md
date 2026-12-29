# Large schemas and merge conflicts

Two branches that each have a migration usually conflict in the dump. That is so with Rails' own `structure.sql`, and it is so here, in every layout. This page says what the conflict is for, how to resolve it, and how to have a single file merged for you. The last part is about large schemas: [one file per object](#one-file-per-object).

## What the conflict is for

Every migration adds its version at the end of the list in `schema_migrations`, so two branches usually meet there, and git stops. That is wanted. Git merges lines, not tables, and it can merge the rest of a dump wrongly without a word:

| Layout | One branch | The other branch | After a merge without a conflict |
|---|---|---|---|
| One file | Renames `payments` to `purchases` | Adds a column to `payments` | The column is in `products`, a third table with the same columns |
| `:per_object` | Drops `carts` and creates the similar table `coupons` | Adds a column to `carts` | The column is in `coupons`: git takes the new file for the renamed one |
| `:chunked` | Drops a table | Adds columns to a table before it, which moves the dropped one into the next file | The dropped table is back |

Such merges are rare, and the conflict in the version list usually makes you look at them.

It can be missing when a branch has merged main and lives on. Its version then stands in the middle of the list, main adds the next one at the end, and git merges both without a word, in every layout. What finds a wrong merge then is [the check in CI](#let-ci-check-the-result).

## Resolve it

Joining the two lists by hand is not enough, for the reasons above. Let your database write the dump:

```bash
git merge main          # stops at the dump. Resolve conflicts in other files as usual
rails db:migrate        # runs the migrations of main, and writes the dump over the conflict
git diff main -- db/    # shows only the changes of your branch
git add -A db/          # -A, because files of a directory can disappear
git commit
```

The dump comes from the database, so it is right when your development database has the migrations of both branches and nothing else.

## The merge driver, for a single file

The gem has a [merge driver](https://git-scm.com/docs/gitattributes#_defining_a_custom_merge_driver) for git. It reads the tables, indexes and functions in the file, merges object by object and joins the two version lists. Two new tables, two new columns of one table, or an index and a view are not a conflict. [What is one](#what-is-a-conflict) is listed below.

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

GitHub does not run merge drivers. It still reports a conflict in the pull request: merge or rebase the branch locally, and push the result.

### What is a conflict

A merge without a conflict has to be the dump of a database that ran the migrations of both branches. The driver only reads the three versions of the file, so it goes by names, and what it is not sure about is a conflict:

- Both branches changed the same column, constraint, index, view or function, in different ways.
- One branch dropped, renamed or changed something, and the other one added or changed a statement with that name in it: an index on a dropped column, a view that reads a changed view, a foreign key to a renamed table. Additions rarely count: a new column only for views, rules, functions, triggers, events and policies that name it, a new function only when there is one of that name already, on MySQL a new index only for foreign keys, a new label of an enum for nothing. Another default or `NOT NULL` only counts for tables and foreign keys, another body of a PostgreSQL function for nothing.
- An object may be another one under a new name, and the other branch renamed, dropped or, when its old name is taken again, used that one.
- Both branches added different things of one name, two primary keys to one table, or, on PostgreSQL, two keys over the same columns: a load would keep one of them.
- Both branches changed who sees the rows of one table: its policies, its row level security, or a function, view, generated column or guarded table that a policy uses. Together they may show more than either of them.
- Each branch dropped another one of two indexes on the same columns, on MySQL on the same first column. A foreign key may need one of them.
- Both branches changed tables of one inheritance tree. Two new partitions of one table are the common case: they may overlap.
- A statement would end up before one it names or needs, such as the table whose serial key creates a sequence it uses, or both branches changed the order of the statements.
- Only one branch has the line breaks of Windows in the file. Set `* text=auto` in `.gitattributes`, and both have the same.
- One branch added a column to a table whose columns the other one put into another order.
- One side of the file is cut off, or still has the markers of an earlier conflict.
- What is not part of a dump: a comment you wrote between two statements, a kind of statement the driver does not know.

Names are compared by the words in them, so a statement that only looks like one of these is a conflict as well: a foreign key from `posts.email` to `users` counts as one that names `users.email`.

What is in conflict stands between conflict markers, everything else is merged, and the driver says why:

```
CONFLICT (schema): db/structure.sql: index index_users_on_email on users: the other side changed users.email
```

When the driver cannot tell the statements of a file apart, the conflict goes from the first line that differs to the last one.

### In a schema directory

Git calls the driver for one file at a time, and only for files that both branches changed. It cannot see there what the table above shows, so it leaves the version list in conflict on purpose whenever both branches ran migrations, also where git alone would merge the list: [resolve it](#resolve-it) as without the driver. It only saves you the conflicts in the other files, such as two new columns of one table:

```
db/schema/**/*.sql merge=schema
```

### What it cannot know

- **Other files.** Only a single file shows it the whole schema.
- **What a dump does not say.** A name that a function puts together at run time. A column that was dropped and added again with the same definition. A table that one branch changed and renamed before it gave the old name to a new one: that looks like a changed table and a new one.
- **Whether two equal changes are one.** When both branches add the same index, it is there once after the merge, although the second migration fails.

The place of a column or statement may be another one than in your database. Of two new columns yours usually comes first, whatever the order of the migrations is; in a single file the same branch comes first in every table. Views, policies, comments on columns and MySQL triggers can also change places in the next dump, which makes no difference to the schema.

## Let CI check the result

The [drift check](drift-check.md#github-actions) finds a wrong merge, whoever made it. Its first step loads the dump into an empty database, which fails when, for example, one branch dropped a column and the other one added an index to it. A column in the wrong table or a table that came back loads without an error. Only the second step finds those: it runs all migrations, which can already fail after such a merge, and compares the result with the dump.

## One file per object

A `structure.sql` of thousands of lines is hard to review. A directory can have one file for each table, view and function:

```ruby
BetterStructureSql.configure do |config|
  config.output_path = 'db/schema'
  config.file_layout = :per_object
end
```

- A review shows which objects changed, and `git log` on one file is the history of one table.
- A branch changes about half as many lines as in the `:chunked` layout, because no table moves from one file to the next.
- In about nine of ten merges the conflict is only in the version list.

| | One file | `:per_object` | `:chunked` |
|---|---|---|---|
| Merges with a conflict only in the version list | 90% | 92% | 78% |
| Files a branch changes, on average | 1 | 4.6 | 4.2 |
| Lines a branch changes, on average | 21 | 26 | 57 |

Measured on three generated histories of 420 migrations, with 112 to 114 tables at the end, dumped from PostgreSQL. In each, about 80 pairs of branches with one to three migrations each, a fifth of which drop or rename a table, were merged by git without the driver (`git merge-tree`, which also detects renamed files). It is 239 merges in all, the same ones for every layout.

The price is the number of files. A schema of 320 tables has 910 of them instead of 27, and one of 3,000 tables, with indexes, foreign keys, types, functions, views and triggers, has 15,602 instead of 219. A dump of more than 65,534 files cannot be stored as a [schema version](../schema_versions.md).

Dump once and commit the result on its own, so that the move does not hide in another change: [Multi-file output](../features/multi-file-output.md).

## Speed

On PostgreSQL and SQLite the number of queries of a dump does not depend on the size of the schema, so a slow network costs a large schema no more than a small one; [a spec](../../spec/integration/query_budget_spec.rb) checks it. On MySQL and MariaDB the dump asks the server once per table, view, sequence, routine, trigger and event, because `SHOW CREATE` is the only complete description.

A dump does not rewrite files whose content did not change. How long yours takes: the [`dump.better_structure_sql` event](../usage.md#events) carries the duration.
