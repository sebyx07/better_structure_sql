#!/usr/bin/env bash
# Database servers for the CI jobs, each named <port>=<image>, for example 5414=postgres:14-alpine.
# `start` returns at once: the image pulls and the boots run while the next steps set up Ruby, where a
# `services:` container would hold the job up first (and could not be given server arguments).
#   .github/scripts/database.sh start <port>=<image>...   postgres:*, mysql:* or mariadb:*
#   .github/scripts/database.sh wait <port>=<image>...    until all accept connections; exit 1 with the log of each that does not
# Superuser: postgres/postgres, or root/root on MySQL and MariaDB. The data is on a RAM disk and nothing
# is flushed: a crash loses everything, which is fine for a server that lives for one job.
# (A `background: true` step would replace the `&`; actionlint 1.7.12 rejects that key.)
set -euo pipefail

usage() { sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
log() { echo "${RUNNER_TEMP:-/tmp}/db-$1.log"; }

# The health commands connect over TCP: the images' first-boot setup server listens on the socket only.
start() {
  local port="${1%%=*}" image="${1#*=}" options arguments
  local mysql=(--skip-log-bin --innodb-flush-log-at-trx-commit=0 --innodb-doublewrite=0 --performance-schema=0)
  case "$1" in
    [0-9]*=postgres:*)
      # Its own PGDATA: the default one moved in 18, and a mount on the old path stops the newer images.
      options=(--publish "127.0.0.1:$port:5432" --env POSTGRES_PASSWORD=postgres --env POSTGRES_DB=better_structure_sql_test
        --env PGDATA=/ram/data --tmpfs /ram --health-cmd 'pg_isready -h 127.0.0.1 -U postgres')
      arguments=(-c fsync=off -c synchronous_commit=off -c full_page_writes=off -c autovacuum=off
        -c wal_level=minimal -c max_wal_senders=0) ;;
    [0-9]*=mysql:*)
      options=(--publish "127.0.0.1:$port:3306" --env MYSQL_ROOT_PASSWORD=root --env MYSQL_INITDB_SKIP_TZINFO=1
        --tmpfs /var/lib/mysql --health-cmd 'mysqladmin ping -h 127.0.0.1 -uroot -proot')
      arguments=("${mysql[@]}") ;;
    [0-9]*=mariadb:*)
      options=(--publish "127.0.0.1:$port:3306" --env MARIADB_ROOT_PASSWORD=root --env MARIADB_INITDB_SKIP_TZINFO=1
        --tmpfs /var/lib/mysql --health-cmd 'healthcheck.sh --connect --innodb_initialized')
      arguments=("${mysql[@]}") ;;
    *) usage ;;
  esac
  rm -f "$(log "$port").failed"
  : >"$(log "$port")"
  # Everything is redirected, or the runner would wait for the step's output to close. Three tries, like `services:`.
  {
    docker pull --quiet "$image" || { sleep 3; docker pull --quiet "$image"; } || sleep 3
    docker run --detach --name "db-$port" --health-interval 1s --health-retries 240 \
      "${options[@]}" "$image" "${arguments[@]}" || touch "$(log "$port").failed"
  } </dev/null >"$(log "$port")" 2>&1 &
}

wait_for() {
  local port="${1%%=*}" image="${1#*=}" state
  [ -e "$(log "$port")" ] || { echo "::error::$1 was not started here: .github/scripts/database.sh start $1"; return 1; }
  while true; do
    # With the image: a container of an earlier start may still hold the port
    state="$(docker inspect --format '{{.State.Status}} {{.State.Health.Status}} {{.Config.Image}}' "db-$port" 2>/dev/null || true)"
    case "$state" in *" healthy $image") echo "$1 is ready (waited $SECONDS s)"; return ;; esac
    if [ -e "$(log "$port").failed" ] || [ "${state%% *}" = exited ] || [ "$SECONDS" -ge 240 ]; then
      echo "::error::$1 did not come up (waited $SECONDS s)."
      cat "$(log "$port")"
      docker logs "db-$port" || true
      return 1
    fi
    sleep 0.3
  done
}

[ "$#" -ge 2 ] || usage
command="$1"
shift
case "$command" in
  start) for server; do start "$server"; done ;;
  wait)
    failed=0
    for server; do wait_for "$server" || failed=1; done
    exit "$failed" ;;
  *) usage ;;
esac
