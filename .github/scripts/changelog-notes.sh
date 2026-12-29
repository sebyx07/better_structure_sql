#!/usr/bin/env bash
# Print docs/changelog/VERSION.md without its title: the body of the GitHub Release (release.yml).
# Fails when the page is missing, has the title of another version or lists nothing, so a release
# cannot ship without notes.
#   .github/scripts/changelog-notes.sh 0.4.0
set -euo pipefail

version="${1:?usage: $0 VERSION}"
page="docs/changelog/$version.md"

fail() {
  echo "::error::$1 How to write it: RELEASE.md." >&2
  exit 1
}

[ -f "$page" ] || fail "$page is missing."
title=$(head -n 1 "$page")
[[ "$title" =~ ^"# $version - "[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] ||
  fail "The first line of $page is '$title', not '# $version - YYYY-MM-DD'."
notes=$(tail -n +2 "$page" | sed '/./,$!d')
grep -qvE '^(#.*|[[:space:]]*)$' <<<"$notes" || fail "$page has a title and no notes."
printf '%s\n' "$notes"
