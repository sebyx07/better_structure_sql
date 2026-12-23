#!/usr/bin/env bash
# Runs the gem end to end in one integration app on one server: migrate from scratch (dumps through the
# gem), load that dump into an empty database, dump again, then the round trips. The server is
# <port>=<name> as in database.sh; the driver is the DB_ADAPTER.
#   .github/scripts/integration-app.sh integration 5414=postgres:14-alpine postgresql
#   .github/scripts/integration-app.sh integration_mysql 3397=mysql:9.7 trilogy
# It works in its own copy of the checkout, so GNU parallel can run servers and drivers side by side
# without sharing db/schema, tmp/ or log/. Every step and failure names the server.
# It drops databases, so it takes only a server that `database.sh start` has started. To run it locally:
# `database.sh start <port>=<image>` first, `docker rm --force --volumes db-<port>` when done.
set -euo pipefail
exec 2>&1

[ "$#" -eq 3 ] || { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
app="$1" server="$2" driver="$3"
leg="$app on ${server#*=} ($driver)"
case "$app" in
  integration) user=postgres round_trips=(bss:round_trip) ;;
  integration_mysql) user=root round_trips=(bss:round_trip bss:fixture_round_trip) ;;
  *) echo "unknown app: $app"; exit 2 ;;
esac

step='setup' copy=''
# After a failure the copy stays: tmp/round_trip/ in it has the dumps that differ
trap 'if [ "$?" -eq 0 ]; then rm -rf "$copy"; else echo "::error::$leg failed at: $step"; fi' EXIT
run() {
  step="$*"
  printf '\n▸ %s: %s\n' "$leg" "$step"
  "$@"
}

root="$(git rev-parse --show-toplevel)"
run "$root/.github/scripts/database.sh" wait "$server"

# The checkout without what .gitignore excludes (the bundle, logs); a deleted file only warns.
copy="$(mktemp -d)"
git -C "$root" ls-files -z --cached --others --exclude-standard |
  tar -C "$root" --create --null --files-from=- --ignore-failed-read | tar -x -C "$copy"
cd "$copy/$app"

unset DATABASE_URL # Rails would use, and drop, that database instead of the one named here
export RAILS_ENV=development REPLACE_DEFAULT_DUMP=true REPLACE_DEFAULT_LOAD=true
export DB_HOST=127.0.0.1 DB_PORT="${server%%=*}" DB_USERNAME="$user" DB_PASSWORD="$user"
export DB_ADAPTER="$driver" DB_NAME="bss_ci_$driver"
export BUNDLE_GEMFILE="$PWD/Gemfile"
# Where setup-ruby installs the bundle
if [ -d "$root/vendor/bundle" ]; then export BUNDLE_PATH="$root/vendor/bundle"; fi

rm -rf db/schema
run bin/rails db:drop db:create db:migrate # an earlier run on this server may have left its databases
run test -s db/schema/_manifest.json
run bin/rails db:drop db:create db:schema:load db:schema:dump
# Dump, load into the emptied test database, dump again, in every layout, then the same for each SQL
# fixture: fails unless the dumps are byte-identical and both databases report the same objects.
for task in "${round_trips[@]}"; do run bin/rails "$task"; done
