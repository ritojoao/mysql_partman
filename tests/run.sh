#!/usr/bin/env bash
# Run the test suite against each MySQL image, one container at a time.
#   tests/run.sh                                  # mysql:8.0.39 mysql:8.4 mysql:latest
#   MPM_IMAGES="mysql:8.4" tests/run.sh           # pick images
#   MPM_IMAGES="mariadb:11.4" tests/run.sh        # MariaDB (client mariadb, event scheduler ON); see docs/mariadb.md
#   MPM_TESTS="tests/test-time-*.sql" tests/run.sh  # pick SQL files (shell tests then skipped)
#   MPM_SHELL="tests/shell/test-*.sh" ...         # pick shell tests (default: all, unless MPM_TESTS is set)
#   MPM_TAG=ops tests/run.sh                      # container mpm-<image>-ops, so two suites can run side by side
#   MPM_MEMORY=1g tests/run.sh                    # memory limit of the container (default 2g: with 900m, MySQL 8.4
#                                                 # and later were OOM killed in test-cov-plain-helpers.sql, 8000 partitions)
# Containers are named mpm-<image>[-<tag>] and removed at the end. See docs/testing.md.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1
read -r -a IMAGES <<< "${MPM_IMAGES:-mysql:8.0.39 mysql:8.4 mysql:latest}"
export PW=mpm-test
TOTAL_FAIL=0
SUMMARY=()

DIST="$("$ROOT/build.sh")" || { echo "build failed"; exit 1; }

source "$ROOT/tests/lib.sh"
pick_tests

cleanup() { if [[ -n "${C:-}" ]]; then docker rm -fv "$C" >/dev/null 2>&1; fi; return 0; }
trap cleanup EXIT

for image in "${IMAGES[@]}"; do
  C="mpm-$(echo "$image" | tr ':./' '---')${MPM_TAG:+-$MPM_TAG}"
  docker rm -fv "$C" >/dev/null 2>&1
  # MariaDB images ship the client as `mariadb`, read MARIADB_ROOT_PASSWORD and start with the event
  # scheduler OFF (MySQL 8 has it ON), so MariaDB gets --event-scheduler=ON. The dump tool is named
  # mariadb-dump there; bin/dump_partition.sh reads it from MYSQLDUMP.
  case "$image" in
    mariadb*|*/mariadb*)
      FLAVOR=mariadb; export MPM_CLIENT=mariadb MYSQLDUMP=mariadb-dump
      ENV_ARGS=(-e MARIADB_ROOT_PASSWORD="$PW"); SRV_ARGS=(--event-scheduler=ON --performance-schema-instrument='wait/lock/metadata/sql/mdl=ON') ;;
    *)
      FLAVOR=mysql; export MPM_CLIENT=mysql; unset MYSQLDUMP
      ENV_ARGS=(-e MYSQL_ROOT_PASSWORD="$PW"); SRV_ARGS=() ;;
  esac
  echo "== $image ($C) [$FLAVOR]"
  docker run -d --name "$C" --memory "${MPM_MEMORY:-2g}" "${ENV_ARGS[@]}" "$image" \
    --innodb-buffer-pool-size=64M --performance-schema=ON ${SRV_ARGS[@]+"${SRV_ARGS[@]}"} >/dev/null || { TOTAL_FAIL=$((TOTAL_FAIL + 1)); continue; }

  # The entrypoint runs a socket-only server first; wait for TCP on the real one.
  for _ in $(seq 1 120); do
    q "SELECT 1" >/dev/null 2>&1 && break
    sleep 1
  done
  echo "   server $(q 'SELECT VERSION()')"

  PASS=0 FAIL=0 FILES=0
  if ! out=$(sql < "$DIST" 2>&1); then
    echo "   install failed: $out"
    FAIL=1
  elif ! sql < "$DIST" >/dev/null 2>&1; then
    echo "   second install failed"
    FAIL=1
  elif ! out=$(sql < "$ROOT/tests/tap/tap.sql" 2>&1); then
    echo "   tap install failed: $out"
    FAIL=1
  else
    # shellcheck disable=SC2086
    for f in $TESTS_GLOB $SHELL_GLOB; do
      [[ -f "$f" ]] || continue
      run_test_file "$f"
    done
  fi
  SUMMARY+=("$image: $FILES files, $PASS passed, $FAIL failed")
  TOTAL_FAIL=$((TOTAL_FAIL + FAIL))
  docker rm -fv "$C" >/dev/null 2>&1
  C=""
done

echo
printf '%s\n' "${SUMMARY[@]}"
(( TOTAL_FAIL == 0 )) && exit 0
exit 1
