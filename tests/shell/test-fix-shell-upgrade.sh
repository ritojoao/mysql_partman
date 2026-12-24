#!/usr/bin/env bash
# bin/upgrade.sh on this machine (with /bin/bash, 3.2 on macOS): no --dist with several dist files, $MYSQL as the
# client, installed == target, and a second run after the dist load failed, against the server under test.
# Drops and reinstalls schema partman; leaves a fresh install of the current version.
# Usage: test-fix-shell-upgrade.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-shell-upgrade.sh <container>}"
source "$(dirname "$0")/../lib.sh"
ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
DIST="$ROOT/dist/mysql_partman--$VERSION.sql"
TW="$(mktemp -d)"
trap 'rm -rf "$TW"' EXIT
export TW

tap_plan 12

# a tree with VERSION and two dist files, and a stub client that says $VERSION is installed
mkdir -p "$TW/tree/bin" "$TW/tree/dist" "$TW/tree/updates"
cp "$ROOT/bin/upgrade.sh" "$TW/tree/bin/"
cp "$ROOT/VERSION" "$TW/tree/"
: > "$TW/tree/dist/mysql_partman--0.1.0.sql"
: > "$TW/tree/dist/mysql_partman--$VERSION.sql"
cat > "$TW/stub" <<STUB
#!/usr/bin/env bash
case "\$*" in *SCHEMATA*) echo 1 ;; *"version()"*) echo $VERSION ;; *) cat >/dev/null ;; esac
STUB
chmod +x "$TW/stub"
out=$(env -u MPM_CLIENT MYSQL="$TW/stub" /bin/bash "$TW/tree/bin/upgrade.sh" --dry-run -- 2>&1) && rc=0 || rc=$?
eq "dry run without --dist, MYSQL as client, installed == target: exit 0" "$rc" 0
eq "it lists the dist file of VERSION only" "$(grep '^  mysql' <<< "$out")" "  mysql_partman--$VERSION.sql"
out=$(env -u MPM_CLIENT MYSQL="$TW/stub" /bin/bash "$TW/tree/bin/upgrade.sh" -- 2>&1) && rc=0 || rc=$?
eq "real run with installed == target: exit 0" "$rc" 0
if [[ "$out" == *"upgraded $VERSION -> $VERSION"* ]]; then pass "the dist file is applied"; else fail "the dist file is applied" "$out"; fi

# the server: the updates are applied but the dist load is lost, so partman.version() is still 1.0.0
cat > "$TW/client" <<STUB
#!/usr/bin/env bash
source "$ROOT/tests/lib.sh"
MPM_CLIENT="\$MPM_CLIENT_REAL"   # upgrade.sh has this wrapper in MPM_CLIENT
if [[ -f "\$TW/lose-dist" && " \$* " != *" -e "* ]]; then
  cat > "\$TW/in.sql"
  if grep -q 'CREATE FUNCTION version()' "\$TW/in.sql"; then echo "ERROR 2013 (HY000): simulated lost connection" >&2; exit 1; fi
  mysql_client "\$@" < "\$TW/in.sql"
else mysql_client "\$@"; fi
STUB
chmod +x "$TW/client"
export C PW MPM_CLIENT_REAL="${MPM_CLIENT:-mysql}"
upg() { MPM_CLIENT="$TW/client" /bin/bash "$ROOT/bin/upgrade.sh" -- 2>&1; }

q "DROP DATABASE IF EXISTS partman"
out=$(sql < "$ROOT/tests/fixtures/mysql_partman--1.0.0.sql" 2>&1) && pass "1.0.0 installs" || fail "1.0.0 installs" "$out"
: > "$TW/lose-dist"
out=$(upg) && rc=0 || rc=$?
eq "first run fails on the dist file" "$rc" 1
eq "version is still 1.0.0" "$(q 'SELECT partman.version()')" "1.0.0"
rm -f "$TW/lose-dist"
out=$(upg) && rc=0 || rc=$?
eq "second run exits 0" "$rc" 0
if [[ "$out" == *"skipping mysql_partman--1.0.0--1.1.0.sql: already applied"* ]]; then pass "the applied update is skipped"
else fail "the applied update is skipped" "$out"; fi
eq "version is $VERSION" "$(q 'SELECT partman.version()')" "$VERSION"

# any other error of an update script still stops the run
mkdir -p "$TW/upd"
echo "SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'partman: update 9.9.9--$VERSION already applied';" > "$TW/upd/mysql_partman--1.0.0--$VERSION.sql"
q "DROP DATABASE partman"
sql < "$ROOT/tests/fixtures/mysql_partman--1.0.0.sql" >/dev/null 2>&1
out=$(MPM_CLIENT="$TW/client" /bin/bash "$ROOT/bin/upgrade.sh" --updates "$TW/upd" -- 2>&1) && rc=0 || rc=$?
eq "another error stops the run" "$rc:$(q 'SELECT partman.version()')" "1:1.0.0"
q "DROP DATABASE partman"
out=$(sql < "$DIST" 2>&1) && pass "leaves a fresh $VERSION install" || fail "leaves a fresh $VERSION install" "$out"
tap_finish
