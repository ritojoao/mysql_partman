#!/usr/bin/env bash
# Run the test suite against each MySQL image, one container at a time.
#   tests/run.sh                         # mysql:8.0.39 mysql:8.4 mysql:latest
#   MPM_IMAGES="mysql:8.4" tests/run.sh  # pick images
# Containers are named mpm-<image> and removed at the end.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
read -r -a IMAGES <<< "${MPM_IMAGES:-mysql:8.0.39 mysql:8.4 mysql:latest}"
export PW=mpm-test
TOTAL_FAIL=0
SUMMARY=()

DIST="$("$ROOT/build.sh")" || { echo "build failed"; exit 1; }

source "$ROOT/tests/lib.sh"
source "$ROOT/tests/cases.sh"

cleanup() { [[ -n "${C:-}" ]] && docker rm -f "$C" >/dev/null 2>&1; }
trap cleanup EXIT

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

  PASS=0 FAIL=0
  if ! out=$(sql < "$DIST" 2>&1); then
    echo "   install failed: $out"
    FAIL=1
  else
    sql < "$DIST" >/dev/null 2>&1 || { echo "   second install failed"; FAIL=1; }
    run_cases
  fi
  SUMMARY+=("$image: $PASS passed, $FAIL failed")
  TOTAL_FAIL=$((TOTAL_FAIL + FAIL))
  docker rm -f "$C" >/dev/null 2>&1
  C=""
done

echo
printf '%s\n' "${SUMMARY[@]}"
exit $(( TOTAL_FAIL > 0 ))
