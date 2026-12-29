# Direction

What the product is for, what "better" means, and where it does not go. Decided for 1.0 on 2026-12-29.
The owner can change any line.

## What the product is for

A clean, deterministic `structure.sql` for a Rails app, written in pure Ruby. The readers are Rails
teams who keep their schema as SQL in git, developers who need the current schema without access to
the database, and coding agents.

Everything else in the gem serves that dump: the directory layouts and the merge driver make it
usable in a team, `verify` and `doctor` say whether it is true and complete, schema versions and the
web UI show what it was.

## What "better" means here

Most important first.

1. **A dump loads back, and is the same every time.** Dump, load into an empty database, dump
   again: byte-identical.
2. **Nothing the database has is silently lost.** An error stops the dump, and what is left out on
   purpose is named.
3. **Complete for what real schemas use.** A release can add object types that were left out before.
4. **PostgreSQL first.** MySQL, MariaDB and SQLite are held to the same round-trip standard for what
   they support.
5. **Safe by default.** The web UI is closed until someone opens it, a restore needs a confirmation.
6. **Usable at very large sizes**, for the machine and for the reviewer.
7. **Documentation that is true**, and short.

## Decided

| Question | Decision |
|---|---|
| 1.0 | The owner asked for it now. It freezes the public API and the dump format: [Versioning](../versioning.md) |
| MySQL, MariaDB, SQLite | PostgreSQL stays the primary target. What the others support has to pass the same round trip |
| PostgreSQL schemas other than `public` | Not in 1.0. They may come later, as an addition to what `config.schemas` accepts |
| Schema versions and the web UI | Kept and maintained. Not a place to grow |

## Out of bounds

The list is `triage.non_goals` in [`.dz/maintainer/maintainer.yml`](../../.dz/maintainer/maintainer.yml).
