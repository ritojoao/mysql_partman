#!/usr/bin/env bash
# Run the test suite against each MySQL image, one container at a time.
#   tests/run.sh                                  # mysql:8.0.39 mysql:8.4 mysql:latest
#   MPM_IMAGES="mysql:8.4" tests/run.sh           # pick images
#   MPM_TESTS="tests/test-time-*.sql" tests/run.sh  # pick SQL files (shell tests then skipped)
#   MPM_SHELL="tests/shell/test-*.sh" ...         # pick shell tests (default: all, unless MPM_TESTS is set)
# Containers are named mpm-<image> and removed at the end. See docs/testing.md.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
read -r -a IMAGES <<< "${MPM_IMAGES:-mysql:8.0.39 mysql:8.4 mysql:latest}"
TESTS_GLOB="${MPM_TESTS:-tests/test-*.sql}"
if [[ -n "${MPM_SHELL:-}" ]]; then SHELL_GLOB="$MPM_SHELL"
elif [[ -n "${MPM_TESTS:-}" ]]; then SHELL_GLOB=""
else SHELL_GLOB="tests/shell/test-*.sh"; fi
export PW=mpm-test
TOTAL_FAIL=0
SUMMARY=()

DIST="$("$ROOT/build.sh")" || { echo "build failed"; exit 1; }

source "$ROOT/tests/lib.sh"

cleanup() { if [[ -n "${C:-}" ]]; then docker rm -f "$C" >/dev/null 2>&1; fi; return 0; }
trap cleanup EXIT

# mysql_file FILE: run a SQL file as TAP output (stdout and stderr together).
mysql_file() {
  docker exec -i -e MYSQL_PWD="$PW" "$C" mysql -uroot -h127.0.0.1 --batch --raw --skip-column-names --force < "$1" 2>&1
}

# check_output NAME OUTPUT: update PASS, FAIL, FILES; print failing lines and a one-line result.
check_output() {
  local name="$1" out="$2" ok nok plan problems=0 bad
  ok=$(grep -c '^ok [0-9]' <<< "$out")
  nok=$(grep -c '^not ok [0-9]' <<< "$out")
  plan=$(grep '^1\.\.[0-9][0-9]*$' <<< "$out" | tail -n 1)
  plan="${plan#1..}"
  bad=$(grep -E '^(not ok |ERROR|# Looks like|# have:|# want:)' <<< "$out")
  FILES=$((FILES + 1))
  PASS=$((PASS + ok))
  FAIL=$((FAIL + nok))
  if [[ -z "$plan" ]]; then
    echo "   $name: no plan line (1..N)"; problems=$((problems + 1))
  elif (( plan != ok + nok )); then
    echo "   $name: plan 1..$plan but $((ok + nok)) assertion lines"; problems=$((problems + 1))
  fi
  if grep -q '^ERROR' <<< "$out"; then problems=$((problems + 1)); fi
  if grep -q '^# Looks like you planned' <<< "$out"; then problems=$((problems + 1)); fi
  FAIL=$((FAIL + problems))
  if (( nok > 0 || problems > 0 )); then
    echo "   FAIL $name: $ok ok, $nok not ok"
    [[ -n "$bad" ]] && sed 's/^/        /' <<< "$bad"
  else
    echo "   ok   $name: $ok ok"
  fi
}

for image in "${IMAGES[@]}"; do
  C="mpm-$(echo "$image" | tr ':./' '---')"
  docker rm -f "$C" >/dev/null 2>&1
  echo "== $image ($C)"
  docker run -d --name "$C" --memory 900m -e MYSQL_ROOT_PASSWORD="$PW" "$image" \
    --innodb-buffer-pool-size=64M --performance-schema=OFF >/dev/null || { TOTAL_FAIL=$((TOTAL_FAIL + 1)); continue; }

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
      if ! out=$(sql < "$ROOT/tests/tap/reset.sql" 2>&1); then
        echo "   reset failed before $f: $out"; FAIL=$((FAIL + 1)); continue
      fi
      if [[ "$f" == *.sql ]]; then
        out=$(mysql_file "$f")
      else
        out=$(bash "$f" "$C" 2>&1)
      fi
      check_output "$(basename "$f")" "$out"
    done
  fi
  SUMMARY+=("$image: $FILES files, $PASS passed, $FAIL failed")
  TOTAL_FAIL=$((TOTAL_FAIL + FAIL))
  docker rm -f "$C" >/dev/null 2>&1
  C=""
done

echo
printf '%s\n' "${SUMMARY[@]}"
(( TOTAL_FAIL == 0 )) && exit 0
exit 1
