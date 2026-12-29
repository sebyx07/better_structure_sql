---
description: Prepare a better_structure_sql release pull request — bump version.rb, turn the unreleased changelog page into the page of the version, verify, open the PR. Merging that PR publishes the gem through CI. Use for release, publish, ship a version, bump the gem version.
argument-hint: [major|minor|patch|auto|X.Y.Z]
---

# /release

**Merging a version bump into `main` is the publish action.** Your job ends at an open, green release PR, plus the merge when the user asked for it. `RELEASE.md` is the procedure: read it first. This file adds what to check around it.

## Target version
$ARGUMENTS (default `auto`)

`auto`: grade every commit of `git log v<current>..HEAD --oneline` and every line of `docs/changelog/unreleased.md` by the table in `docs/versioning.md`, and take the highest. Major → the owner's explicit go-ahead first.

## Steps

1. **Preflight** — any failure → stop and report.
   - `git fetch origin && git status --short` clean, on an up-to-date `main`
   - `gh run list --branch main --limit 1` is green
   - `docs/changelog/unreleased.md` has entries; none → draft them from `git log v<current>..HEAD` and get approval
   - the version is unused: `git tag -l vX.Y.Z` prints nothing and `gem list -r better_structure_sql --all` does not list X.Y.Z
2. **Branch:** `git checkout -b release/X.Y.Z`. No other release PR may be open: `gh pr list --search 'release: in:title' --state open` prints nothing.
3. **Bump:** `RELEASE.md` § Cutting a release, steps 1 to 3.
4. **Verify:** `.github/scripts/changelog-notes.sh X.Y.Z` prints what you want to read on GitHub; `bin/check` green; `gem build better_structure_sql.gemspec` without warnings, then delete the built `.gem`. `git status --short` names the version file, four lockfiles, `CHANGELOG.md` and two pages of `docs/changelog/`.
5. **PR:** one commit `release: X.Y.Z` containing only the bump. `git push -u origin HEAD`, then `gh pr create --title "release: X.Y.Z"` with the new changelog section as the body. The title is a contract: the `release-due` checkup finds an open release PR by it. `gh pr checks --watch`.
6. **Merge** only on green and only when the user asked for the release to go out: `gh pr merge --squash --delete-branch`. Then watch the publish: `gh run watch $(gh run list --workflow release.yml --limit 1 --json databaseId --jq '.[0].databaseId')`.
7. **Confirm:** `gem list -r better_structure_sql` shows X.Y.Z and `gh release view vX.Y.Z` exists. Report both, or report which job of `release.yml` failed and apply `RELEASE.md` § If a release fails.

## Never

- Never `gem push`, never `rake release`, never `gem yank` (yanking is the owner's call).
- Never create or push a `v*` tag — `release.yml` owns tagging.
- Never reuse a version number that reached RubyGems. A version that never got there keeps its number.
- Never mix feature work into the release PR.
