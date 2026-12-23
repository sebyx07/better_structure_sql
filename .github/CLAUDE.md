# .github/ — CI, canary, release

Outside contributors do not change `.github/`, `bin/`, the gemspec or `VERSION` (owner only; dependency-bot bumps exempt): `.dz/maintainer/maintainer.yml`.

## Workflows

| File | Trigger | Does |
|---|---|---|
| `workflows/ci.yml` | pull request, push to `main`, manual, `workflow_call` from `release.yml` | The gate. Ends in the aggregate job **`CI OK`** |
| `workflows/canary.yml` | monthly cron, manual | Ruby head, Rails edge, the `latest` PostgreSQL, MySQL and MariaDB images. **Not** part of `CI OK`; the monthly `improve` checkup (`.dz/schedules/improve.md`) reads it |
| `workflows/release.yml` | push to `main` touching `lib/better_structure_sql/version.rb`, manual on `main` | Verify, publish, tag, GitHub Release |
| `workflows/deploy-docs.yml` | push to `main` touching `site/**`, `llms.txt` or `version.rb`, manual | Lints, tests and builds `site/`, then deploys it to GitHub Pages from `main`. Pull requests are graded by the `site` job of `ci.yml` |
| `dependabot.yml` | weekly, Monday | bundler (the gem and the three integration apps), actions, npm for `site/`, docker-compose (PostgreSQL and MySQL majors excluded: they go into `ci.yml` first): minor+patch as one PR per ecosystem, security updates batched into one more, majors individually, at most 3 open version-update PRs per ecosystem (security updates have Dependabot's own cap), 14-day cooldown. The maintainer agent is the only merger; there is no auto-merge workflow |
| `zizmor.yml` | - | Reviewed exceptions for the workflow security linter |
| `scripts/database.sh start <port>=<image>...`, `wait <port>=<image>...` | `ci.yml`, `canary.yml` | Boots PostgreSQL, MySQL or MariaDB containers in the background (data on a RAM disk, no durability), then waits until all answer; names each server that does not and prints its log. The ports are bound to 127.0.0.1 |
| `scripts/integration-app.sh <app> <port>=<name> <driver>` | `ci.yml`, `canary.yml` | One integration app on one server, in its own copy of the checkout. It drops databases, so it takes only a server that `database.sh start` started; that way it runs locally too (`integration/CLAUDE.md`) |
| `scripts/changelog-notes.sh <version>` | called by `release.yml` | Prints that version's `CHANGELOG.md` section; fails when missing or empty |

## `ci.yml` jobs

| Job | Checks |
|---|---|
| `changes` | Reads the changed files: `code=false` when none of the jobs from `locked` down reads any of them (`*.md`, `docs/`, `site/`, `.claude/`, `.dz/`, Docker files; the list is in the job, with the pages that a spec reads and that count as code). Those jobs then skip; anything unreadable counts as code |
| `workflows` | actionlint + zizmor on `.github/workflows`, shellcheck on `.github/scripts` and the Bash scripts of `bin/`; `bin/repo-guards` |
| `site` | `npm ci`, lint, test, build in `site/`. Always runs: its tests compare the site with `lib/` and `llms.txt` and check links to repository files |
| `locked` | The committed `Gemfile.lock` and `.ruby-version`: `bin/parallel-rspec` on the in-memory SQLite default of `config/database.yml`, then `bin/check` (RuboCop + RSpec, the local gate) on PostgreSQL. `BSS_PG_SERVERS` makes `bin/check` run the specs that need a database on every listed server too |
| `matrix` | Plain rspec (the serial path) on `gemfiles/matrix.gemfile` (unlocked, `RAILS_VERSION`): each supported Ruby and Rails at least once, not the cross product |
| `integration` | One job per app (PostgreSQL; MySQL and MariaDB): one bundle, then `scripts/integration-app.sh` for every server and driver in parallel |
| `integration-sqlite` | Migrate and `db:schema:dump_better`, assert `db/structure/_manifest.json`, then `bss:round_trip` |
| `package` | `gem build --strict`, install into an empty `GEM_HOME` without Bundler, `require` it, run `better_structure_sql --help` |
| `ci-ok` (`CI OK`) | Fails unless every job above succeeded; cancelled counts as failed, and so does skipped unless `changes` said `code=false` |

`integration-app.sh`: migrate from scratch (dumps through the gem), assert `db/schema/_manifest.json`, `db:drop db:create db:schema:load db:schema:dump`, `bss:round_trip`, and on MySQL `bss:fixture_round_trip`.

A pull request runs `bin/check` on one PostgreSQL major, the floor row and the newest row of `matrix`, and in `integration` the oldest and newest PostgreSQL major and the newest LTS of MySQL and of MariaDB. A push to `main` that `changes` counts as code, a manual run and a release run everything.

Fast because setup is shared or overlapped, never because less is tested:

- No `services:`. They hold the job until the database is healthy and take no server arguments; `scripts/database.sh start` returns at once and Ruby installs meanwhile. Put `start` right after the checkout and `wait` right before the first step that needs the server.
- Every bundle is cached by `ruby/setup-ruby` (`bundler-cache: true`). The integration apps add `BUNDLE_FROZEN: 'false'`: their lockfiles pin the path-sourced gem's version, which every release bumps.
- Set `DB_ADAPTER` on the step that runs `integration_mysql`, never on the job: its Gemfile installs only the driver named there, and the shared cache would then lack the other.
- `libmysqlclient-dev`, GNU parallel, shellcheck and pipx come with the runner image. No `apt-get`.
- A server version is a list entry, not a job: servers and drivers that need the same bundle share one job. Only another Ruby, Rails or bundle earns a job.
- One failing server never hides another: GNU parallel runs all of them, and every step and `::error::` names the server and the driver.
- MySQL runs without its binary log, so CI accepts a routine that a default server rejects with error 1418 (no `DETERMINISTIC`, `NO SQL` or `READS SQL DATA`).

Rules:

- **Branch protection requires only `CI OK`.** A new job must be added to `ci-ok`'s `needs`, or it gates nothing. Live ruleset: `gh api repos/sebyx07/better_structure_sql/rulesets`.
- `bin/repo-guards` (run by `bin/check` and by the `workflows` job) fails when `ci.yml` stops running the full `bin/check`, when a spec reads a page of the documentation that the `changes` job does not know (`in_specs`), when a file agents read (`CLAUDE.md`, `AGENTS.md`, `.claude/**`, `llms.txt`, `.mcp.json`) holds a zero-width or bidi character or an HTML comment, when committed settings set `ANTHROPIC_BASE_URL` or `enableAllProjectMcpServers`, or when the root `CLAUDE.md` reaches 12,000 characters.
- `bin/check` **is** the PostgreSQL leg of `locked` (the only place RuboCop runs in CI). It does **not** run the matrix, the SQLite leg, the integration apps, the package build or the workflow linters. Green locally can still be red in CI; read the failed job, its log names the command.
- The matrices in `ci.yml` and `canary.yml` are the only place supported versions are listed. Docs link here; never copy the list.
- Version floors change in three places together: the gemspec, the lowest `matrix` row, `CHANGELOG.md` (breaking). An end-of-life database major stays until the owner drops it.
- Actions are pinned to a commit SHA with the version in a trailing comment; `persist-credentials: false` on checkout; top-level `permissions: contents: read`, widened per job only. zizmor fails the build otherwise. A new exception goes in `zizmor.yml` with the reason.
- Editing a workflow: `docker run --rm -v "$PWD:/repo" -w /repo rhysd/actionlint:<version in ci.yml> -color` and `uvx zizmor==<version in ci.yml> .github/workflows` before pushing.
- A red canary never blocks a PR; fix it in its own PR before the upstream release ships.

## Release lane

Source of truth: `RELEASE.md`. Prepare with `/release` (`.claude/commands/release.md`).

1. PR titled `release: <version>`: bump `VERSION` in `lib/better_structure_sql/version.rb`; move `## [Unreleased]` in `CHANGELOG.md` into `## [<version>] - YYYY-MM-DD`, leaving an empty `Unreleased`; `bundle install` to refresh the gem's own version in `Gemfile.lock`. Check: `.github/scripts/changelog-notes.sh <version>`.
2. `CI OK` green, merge. **The merge is the release.**
3. `release.yml`: `version` (reads `VERSION`, asks rubygems.org and GitHub what already exists; a stray tag on another commit fails the run) -> `verify` (the whole `ci.yml`) -> `publish` (RubyGems trusted publishing, OIDC, environment `release`, no API key) -> `github-release` (tag `v<version>`, notes from the CHANGELOG, `.gem` attached).

Rules:

- Never `gem push`, `rake release`, or push a `v*` tag. The tag is an output of the release, created after RubyGems has the gem.
- A merge that does not change `version.rb` publishes nothing. Do not write "released" in a PR or issue until the gem is on rubygems.org: `gem info better_structure_sql --remote`.
- A published version is never pushed again. Failed before the push: fix on `main`, same version. Failed after the push: run the workflow by hand on `main` before the next bump merges; it skips verify and publish, tags the commit that set `VERSION` (not `main`'s head) and attaches the gem fetched from RubyGems. Broken release: the owner yanks it, then a new patch version.
- Prerelease: RubyGems form `1.0.0.rc1`, tagged `v1.0.0-rc1`.
- `deploy-docs.yml` also runs on a `version.rb` change: the site shows the gem version. A red `site` job stops a release like any other red job.
- The weekly `release-due` checkup (`.dz/schedules/release-due.md`) decides when a release PR is opened; a fix for a published high or critical advisory in what ships is the one release the owner may cut off-cycle.
- A breaking change needs the owner's decision before merge, and an `### Upgrading` entry in the CHANGELOG.
