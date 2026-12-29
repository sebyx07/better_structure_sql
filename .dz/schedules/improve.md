# Brief: monthly improvement

Fired on the first Tuesday of the month (UTC days 1-7, `weeks_of_month: [1]`) by `schedules: improve`
in `.dz/maintainer/maintainer.yml`. It runs as a devops task (`mode: devops`): a shell on a checkout,
delivering one pull request.

better_structure_sql is maintained by agents only. Once a month, leave it measurably better and one
step ahead of the next PostgreSQL, MySQL, SQLite, Rails and Ruby release. Read `CLAUDE.md` first: its
non-negotiables bind every change. `docs/idea/direction.md` says what "better" means and what is out
of bounds. `bin/check` must be green before any PR.

## Rows

- `canary-red`: the latest `canary.yml` run (Ruby head, Rails edge, newest PostgreSQL, MySQL and MariaDB) failed, or none ran in the last 14 days (§1).
- `upstream-release`: a new upstream release this gem must track is not yet covered by CI or the canary (§2).
- `determinism-or-roundtrip`: a schema whose dump differs between two runs, or does not load into an empty database and dump identically again (§3).
- `dep-major`: a dependency major Dependabot could not land (§4 item 2).
- `correctness`: an open `bug` issue, an adapter parity gap, or an unquoted introspection query (§4 item 3).
- `docs-drift`: a claim in `README.md`, `CLAUDE.md`, `llms.txt` or `site/` no longer matches the code (§4 item 4).
- `dead-code`: dead code, duplicated logic, or a slow or flaky spec (§4 item 5).

## 1. Canary first

`gh run list --workflow canary.yml --limit 1 --json databaseId,conclusion,headSha,createdAt,url`. It runs
every Sunday; when no run is younger than 14 days, start one (`gh workflow run canary.yml`) and read it.

Red: follow the steps in the header of `.github/workflows/canary.yml`: grade today's `main` with a new run
before you touch anything, fix every failure of that run in one pull request, prove it with a run on your branch.
**"No change needed" is an answer only with the URL of a green run on `main`.**

## 2. Upstream releases this gem tracks

Compare each against what `.github/workflows/ci.yml`, `canary.yml`, `docker-compose*.yml` and the
gemspec cover:

| Upstream | Where to look |
|---|---|
| PostgreSQL majors and minors | `https://www.postgresql.org/support/versioning/` and `curl -s 'https://hub.docker.com/v2/repositories/library/postgres/tags?page_size=100&name=-alpine'` |
| MySQL LTS and innovation | `https://dev.mysql.com/doc/relnotes/mysql/` and `https://hub.docker.com/v2/repositories/library/mysql/tags?page_size=100` |
| SQLite | `https://www.sqlite.org/changes.html`; `curl -s https://rubygems.org/api/v1/versions/sqlite3/latest.json` |
| Rails | `curl -s https://rubygems.org/api/v1/versions/rails.json` (newest stable and pre-releases) |
| Ruby | `https://www.ruby-lang.org/en/downloads/releases/` and `https://cache.ruby-lang.org/pub/ruby/index.txt` |
| rubyzip, pg, mysql2 | `curl -s https://rubygems.org/api/v1/versions/<gem>/latest.json` |
| actionlint, zizmor (pinned in `ci.yml`, where Dependabot does not see them) | `gh release view --repo rhysd/actionlint`, `--repo zizmorcore/zizmor` |

A new PostgreSQL major means: add it to the CI matrix (or the canary first if it is a beta), run
the suite against it, and check the catalog columns the adapter reads still exist (release notes'
"Migration" / "System catalogs" sections). A new Rails or Ruby stable goes into the CI matrix; a
new major of a runtime dependency gets its floor checked in the gemspec. Dropping a Ruby, Rails or
database version: `docs/versioning.md` says which release may do it. One that is still maintained
upstream is a major, so the owner's. A dropped floor changes the gemspec, the lowest `matrix` row and
the changelog together.

## 3. Schemas nobody thought of

The canary runs the round trip on random schemas and on the integration apps every week. Go where its
generator does not: on a throwaway container, load the schema of a well-known public Rails application or
of PostgreSQL's own regression suite, dump it, load the dump into an empty database, dump again, and run
`db:schema:doctor`. More random seeds: `BSS_FUZZ_RUNS=2000 bin/check files spec/integration/fuzz_round_trip_spec.rb`.

A dump that differs, does not load, or lacks an object that the doctor does not name is a
`determinism-or-roundtrip` bug: add the object to a round-trip fixture, watch it fail, fix `lib/`.

## 4. Pick at most three improvements, in this order

1. Anything the canary, §2 or §3 found.
2. Dependency majors Dependabot can't do (grouped bumps that failed, Rails majors in `integration*/`).
3. Correctness and safety: open issues labelled `bug`; an adapter capability one adapter has and
   another lacks without a `supports_*?` no-op; any introspection query interpolating an unquoted
   name; an engine view rendering stored content unescaped. Every fix comes with a spec.
4. Docs drift: a claim in `README.md`, `docs/`, a `CLAUDE.md` or a brief of `.dz/schedules/` that the
   code contradicts. `site/tests/facts.test.js` compares the options, tasks and directory names of the
   site already.
5. Simplification: dead code, duplicated logic, slow or flaky specs.

## 5. Ship

This run delivers one pull request: the highest-ranked improvement, small and reviewable, titled
with what it changes. File each of the others (two at most) as its own ask, with the evidence. The
body gives the evidence: the failing canary log, the upstream release URL, the diff of two dumps,
or the spec that failed before. User-visible changes get an entry in `docs/changelog/unreleased.md`. Never
bump the version here (the `release-due` checkup does that). A change that `docs/versioning.md` calls
major is the owner's decision: file one issue for it, no pull request.

A change under `.github/` (a matrix row, a new job or step, a workflow) never shares a pull request
with code. Open it on its own and say in the body that it changes CI: the platform's merge gate
proves only an action pinned to a commit SHA or a narrowed permission on the agent's own pull
requests, and holds every other workflow edit for the owner. Never edit `.dz/maintainer/` here.

If nothing is worth changing this month, do nothing: no empty PRs, no churn.
