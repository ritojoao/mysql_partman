#!/usr/bin/env bash
# bin/upgrade.sh: --dry-run lists the update scripts and the dist file in order and changes nothing, a real run
# upgrades a 0.5.0 install to the current version, a second run says "already at", and a missing schema exits 2.
# The script runs inside the container (copied in with docker cp); with run-local.sh it runs on this machine
# against $MPM_HOST.
# Drops and reinstalls schema partman; leaves a fresh install of the current version.
# Usage: test-upgrade-script.sh <container>   (PW in the environment)
C="${1:?usage: test-upgrade-script.sh <container>}"
source "$(dirname "$0")/../lib.sh"

ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
DIST="$ROOT/dist/mysql_partman--$VERSION.sql"
FIX5="$ROOT/tests/fixtures/mysql_partman--0.5.0.sql"

if [[ -n "${MPM_HOST:-}" ]]; then
  DIR=""
  cleanup() { :; }
  upg() {
    MYSQL_PWD="$PW" MPM_CLIENT="${MPM_CLIENT:-mysql}" bash "$ROOT/bin/upgrade.sh" "$@" -- \
      -h"$MPM_HOST" -P"${MPM_PORT:-3306}" -u"${MPM_USER:-root}"
  }
else
  DIR=/tmp/mpm-upgrade-test
  docker exec "$C" rm -rf "$DIR" && docker exec "$C" mkdir -p "$DIR/bin" "$DIR/dist" \
    && docker cp "$ROOT/bin/upgrade.sh" "$C:$DIR/bin/upgrade.sh" \
    && docker cp "$ROOT/updates/." "$C:$DIR/updates" \
    && docker cp "$DIST" "$C:$DIR/dist/mysql_partman--$VERSION.sql"
  cleanup() { docker exec "$C" rm -rf "$DIR" >/dev/null 2>&1; }
  upg() {
    docker exec -i -e MYSQL_PWD="$PW" -e MPM_CLIENT="${MPM_CLIENT:-mysql}" "$C" bash "$DIR/bin/upgrade.sh" "$@" -- \
      -uroot -h127.0.0.1
  }
fi

tap_plan 18

# An option without its value is a usage error (64) with one line on stderr. Needs no server, so it runs on MariaDB too.
# Called without the "-- client args" tail: with it, the next word would be taken as the value.
if [[ -n "${MPM_HOST:-}" ]]; then upg_bare() { bash "$ROOT/bin/upgrade.sh" "$@" 2>&1; }
else upg_bare() { docker exec "$C" bash "$DIR/bin/upgrade.sh" "$@" 2>&1; }; fi
for opt in --dist --updates; do
  out=$(upg_bare "$opt") && rc=0 || rc=$?
  if (( rc == 64 )) && [[ "$out" == *"$opt needs"* && "$(wc -l <<< "$out" | tr -d ' ')" == 1 ]]; then pass "$opt without a value exits 64"
  else fail "$opt without a value exits 64" "exit $rc" "$out"; fi
done
# An empty value is treated like a missing one, for both options.
bad=""
for opt in --dist --updates; do
  out=$(upg_bare "$opt" "") && rc=0 || rc=$?
  if ! (( rc == 64 )) || [[ "$out" != *"$opt needs"* || "$(wc -l <<< "$out" | tr -d ' ')" != 1 ]]; then bad="$bad $opt(exit $rc: $out)"; fi
done
if [[ -z "$bad" ]]; then pass "an empty --dist or --updates value exits 64"
else fail "an empty --dist or --updates value exits 64" "" "$bad"; fi

# Released fixtures are MySQL dumps and cannot load on MariaDB: report the whole plan as SKIP.
if is_mariadb; then
  for ((i = 1; i <= 15; i++)); do skip "upgrade check $i" "mariadb: old release fixtures cannot load on MariaDB"; done
  tap_finish
  exit 0
fi
q "DROP DATABASE IF EXISTS partman"

# ---- dry run ----------------------------------------------------------------------------------
out=$(sql < "$FIX5" 2>&1) && pass "0.5.0 fixture installs" || fail "0.5.0 fixture installs" "$out"
eq "version 0.5.0" "$(q 'SELECT partman.version()')" "0.5.0"
out=$(upg --dry-run 2>&1) && rc=0 || rc=$?
eq "dry run exits 0" "$rc" "0"
eq "dry run lists the update scripts, then the dist file, in order" \
  "$(grep '^  mysql_partman--' <<< "$out" | tr -d ' ' | paste -sd, -)" \
  "mysql_partman--0.5.0--0.6.0.sql,mysql_partman--0.6.0--0.7.0.sql,mysql_partman--0.7.0--0.8.0.sql,mysql_partman--0.8.0--0.9.0.sql,mysql_partman--0.9.0--1.0.0.sql,mysql_partman--1.0.0--1.1.0.sql,mysql_partman--1.1.0--1.2.0.sql,mysql_partman--1.2.0--1.3.0.sql,mysql_partman--$VERSION.sql"
eq "dry run changed nothing" "$(q 'SELECT partman.version()')" "0.5.0"

# ---- real run ---------------------------------------------------------------------------------
out=$(upg 2>&1) && rc=0 || rc=$?
eq "upgrade exits 0" "$rc" "0"
[[ "$out" == *"upgraded 0.5.0 -> $VERSION"* ]] && pass "upgrade prints upgraded 0.5.0 -> $VERSION" \
  || fail "upgrade prints upgraded 0.5.0 -> $VERSION" "$out"
eq "version is $VERSION after the upgrade" "$(q 'SELECT partman.version()')" "$VERSION"
eq "part_config has the newest column (datetime_string)" \
  "$(q "SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config' AND COLUMN_NAME = 'datetime_string'")" "1"

# ---- second run -------------------------------------------------------------------------------
out=$(upg 2>&1) && rc=0 || rc=$?
eq "second run exits 0" "$rc" "0"
[[ "$out" == *"already at $VERSION"* ]] && pass "second run prints already at $VERSION" \
  || fail "second run prints already at $VERSION" "$out"
eq "version still $VERSION after the second run" "$(q 'SELECT partman.version()')" "$VERSION"

# ---- not installed ----------------------------------------------------------------------------
q "DROP DATABASE partman"
out=$(upg 2>&1) && rc=0 || rc=$?
eq "exit code 2 when partman is not installed" "$rc" "2"
[[ "$out" == *"partman: not installed; load the dist file instead"* ]] && pass "not installed message" \
  || fail "not installed message" "$out"

out=$(sql < "$DIST" 2>&1) && pass "leaves a fresh $VERSION install" || fail "leaves a fresh $VERSION install" "$out"
cleanup
tap_finish
