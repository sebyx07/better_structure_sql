# Releasing better_structure_sql

`BetterStructureSql::VERSION` in `lib/better_structure_sql/version.rb` is the
single source of truth. **Merging a pull request that changes it is the
release.** Nobody tags or runs `gem push` by hand: the tag is an output of the
release, created only after RubyGems has the gem.

## Cutting a release

1. Which number: [docs/versioning.md](docs/versioning.md). Set `VERSION`; a
   prerelease uses the RubyGems form `1.0.0.rc1` and is tagged `v1.0.0-rc1`.
2. The changelog. `<version>` is exactly `VERSION`:
   - `git mv docs/changelog/unreleased.md docs/changelog/<version>.md`, change its
     first line to `# <version> - YYYY-MM-DD`, drop sections without an entry. The
     rest of the page becomes the GitHub release, so write it for users.
   - A new `docs/changelog/unreleased.md`: `# Unreleased`, then `## Added`,
     `## Changed` and `## Fixed`.
   - A row for the version in `CHANGELOG.md`, below the one of Unreleased.
   - A final version after a prerelease: its page has the entries of the prerelease
     pages too. Who updates from the last final version reads only this one.

   `.github/scripts/changelog-notes.sh <version>` prints what the release will
   say, and `bin/repo-guards` compares the pages, the index and `VERSION`.
3. Four lockfiles record the version. CI fails on a stale `Gemfile.lock`; a stale one
   of an integration app is a surprise in somebody's next `git status`:
   ```bash
   for dir in . integration integration_mysql integration_sqlite; do (cd "$dir" && bundle lock); done
   ```
4. `bin/check`, then a pull request titled `release: <version>` with nothing but
   the above in it. Let `CI OK` go green, merge.

Two reasons for a pull request of its own: the weekly `release-due` checkup finds
an open release by that title, and GitHub starts `release.yml` only when
`version.rb` is among the first 300 changed files of the push.

## What CI does (`.github/workflows/release.yml`)

On a push to `main` that touches `version.rb` (or a manual run on `main`):

1. **version**: reads `VERSION`, asks rubygems.org whether it exists, and checks
   whether the GitHub release exists. A tag already pointing at another commit
   for an unpublished version fails the run, and so do missing notes.
2. **verify**: runs the whole CI workflow (`ci.yml`).
3. **sign**: builds the gem and signs it with [Sigstore](https://www.sigstore.dev)
   under the identity of the workflow. A job of its own, without the environment
   `release`: a token that the signer requests there cannot publish.
4. **publish**: builds the same gem again and pushes it with the signature through
   RubyGems trusted publishing (OIDC, environment `release`). rubygems.org refuses a
   signature for other bytes, and shows the commit and the run the gem comes from.
   Skipped, like **verify** and **sign**, when the version is on RubyGems already:
   a published version is never pushed again.
5. **github-release**: creates tag `v<version>` and the GitHub release with the
   notes and the `.gem` attached. After a publish in the same run the tag is the
   commit that was built. When publish was skipped (see below) the tag is the
   newest commit on `main` that set that `VERSION`, and the attached `.gem` is
   downloaded from RubyGems, never rebuilt. A prerelease is marked as one: GitHub,
   RubyGems and the docs site keep the last final version as the current one.

The build is reproducible: `gem build better_structure_sql.gemspec` on the tag,
with the Ruby of `.ruby-version` and `umask 022`, gives the SHA-256 that
rubygems.org shows.

## If a release fails

| What happened | Do |
|---|---|
| Anything before the step "Push the gem" | Nothing is published. A passing failure (rubygems.org, Sigstore, a runner): re-run the failed jobs. Otherwise fix it on `main` with the same version, then Actions → Release → Run workflow, on `main` |
| "Push the gem" failed, but the version is on rubygems.org | Run workflow, on `main`. Not "re-run failed jobs": that pushes again, and RubyGems refuses |
| **github-release** failed | Re-run the failed job, or Run workflow, on `main`. It skips verify and publish. Commits merged since do not matter |
| The same, and `main` has a newer `VERSION` already | By hand: `gh release create v<version> --target <the commit that set it>`, with the notes of the script above and the gem from `gem fetch` |
| The published gem is broken | The owner yanks it (`gem yank better_structure_sql -v <version>`), and the fix is a new patch version. A version that reached RubyGems is never used again |

Merge one release at a time: GitHub keeps one run waiting, and a third one
replaces it.

## One-time setup

- rubygems.org → better_structure_sql → Trusted publishers → GitHub Actions:
  repository `sebyx07/better_structure_sql`, workflow `release.yml`,
  environment `release`. **No second publisher without an environment**: every job of
  `release.yml` with `id-token: write` could publish then, the signer included.
- GitHub → Settings → Environments: an environment named `release`
  (deployment branches: `main` only). No secrets are needed.
