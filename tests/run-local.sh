#!/usr/bin/env bash
# Run the test suite against a server that is already running (needs the mysql client).
#   tests/run-local.sh -h HOST -P PORT -u USER [-p PASSWORD]
#   MPM_TESTS="tests/test-time-*.sql" tests/run-local.sh -h 127.0.0.1 -u root -p secret
#   MPM_REPLICATION_IMAGE=mysql:8.4 tests/run-local.sh ...   # also run the source + replica test (opt-in, see docs/testing.md)
# WARNING: use a disposable server only. The run drops schemas t, t_archive and tap and truncates the partman tables;
# the shell tests also drop schemas (partman, u, tup and others), create and drop users and use SET GLOBAL.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1
export MPM_HOST=127.0.0.1 MPM_PORT=3306 MPM_USER=root PW=""
usage() { echo "usage: tests/run-local.sh -h HOST -P PORT -u USER [-p PASSWORD]" >&2; exit 2; }
while getopts "h:P:u:p:" opt; do
  case "$opt" in
    h) MPM_HOST="$OPTARG" ;;
    P) MPM_PORT="$OPTARG" ;;
    u) MPM_USER="$OPTARG" ;;
    p) PW="$OPTARG" ;;
    *) usage ;;
  esac
done
export MPM_HOST MPM_PORT MPM_USER PW

if [[ -z "${MPM_CLIENT:-}" ]]; then
  if command -v mysql >/dev/null 2>&1; then MPM_CLIENT=mysql; else MPM_CLIENT=mariadb; fi
fi
export MPM_CLIENT
if [[ -z "${MYSQLDUMP:-}" && "$MPM_CLIENT" == mariadb* ]]; then export MYSQLDUMP=mariadb-dump; fi
command -v "$MPM_CLIENT" >/dev/null 2>&1 || { echo "$MPM_CLIENT client not found in PATH" >&2; exit 2; }

echo "WARNING: this run DROPs schemas t, t_archive and tap and TRUNCATEs partman.part_config," >&2
echo "         partman.part_log, partman.part_async_queue, partman.part_throttle and partman.part_settings on $MPM_HOST:$MPM_PORT." >&2
echo "         The shell tests also DROP schemas (partman, u, tup and others), create and drop users and use SET GLOBAL." >&2
echo "         Use a disposable server only." >&2

DIST="$("$ROOT/build.sh")" || { echo "build failed"; exit 1; }

source "$ROOT/tests/lib.sh"
pick_tests

echo "== $MPM_HOST:$MPM_PORT"
if ! out=$(q 'SELECT VERSION()' 2>&1); then echo "   cannot connect: $out"; exit 1; fi
echo "   server $out"

PASS=0 FAIL=0 FILES=0
if ! out=$(sql < "$DIST" 2>&1); then
  echo "   install failed: $out"
  exit 1
elif ! out=$(sql < "$ROOT/tests/tap/tap.sql" 2>&1); then
  echo "   tap install failed: $out"
  exit 1
fi
# shellcheck disable=SC2086
for f in $TESTS_GLOB $SHELL_GLOB; do
  [[ -f "$f" ]] || continue
  run_test_file "$f"
done

echo
echo "$MPM_HOST:$MPM_PORT: $FILES files, $PASS passed, $FAIL failed"

# Opt-in, never in the default run (two containers at once): MPM_REPLICATION_IMAGE=mysql:8.4 starts a source and a
# replica of that image with Docker (not the server above) and runs tests/replication/run.sh; BINLOG_FORMAT is passed on.
if [[ -n "${MPM_REPLICATION_IMAGE:-}" ]]; then
  echo "== replication test on $MPM_REPLICATION_IMAGE"
  env -u MPM_HOST -u MPM_PORT -u MPM_USER -u MPM_CLIENT -u MYSQLDUMP -u PW \
    bash "$ROOT/tests/replication/run.sh" "$MPM_REPLICATION_IMAGE" || FAIL=$((FAIL + 1))
fi
(( FAIL == 0 )) && exit 0
exit 1
