#!/usr/bin/env bash
# tests/lint.sh rejects SET sql_log_bin and SET PERSIST[_ONLY] (docs/architecture.md: nothing that needs SUPER),
# names file:line, and ignores the same text in comments and string literals. Needs no server.
# Each case appends one line to a copy of an sql file in a scratch tree, so the repo is never modified.
# Usage: test-lint-set-rules.sh <container>   (unused)
source "$(dirname "$0")/../lib.sh"
ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/tests" "$WORK/bin"
cp "$ROOT/tests/lint.sh" "$WORK/tests/"
cp "$ROOT/bin/check-update-guard.sh" "$WORK/bin/"
cp -R "$ROOT/sql" "$ROOT/updates" "$WORK/"

TARGET="sql/procedures/_fail.sql"
ORIG="$WORK/target.orig"
cp "$WORK/$TARGET" "$ORIG"
[[ -z "$(tail -c1 "$ORIG")" ]] || echo >> "$WORK/$TARGET" # file must end with a newline before the appended line
cp "$WORK/$TARGET" "$ORIG"

# lint_with LINE: append LINE to the target, run lint, set OUT and RC, restore the target.
lint_with() {
  cp "$ORIG" "$WORK/$TARGET"
  printf '%s\n' "$1" >> "$WORK/$TARGET"
  RC=0
  OUT=$(bash "$WORK/tests/lint.sh" 2>&1) || RC=$?
  cp "$ORIG" "$WORK/$TARGET"
}

# rejected LINE: lint exits 1 and reports the appended line.
rejected() {
  local want
  want="$TARGET:$(( $(wc -l < "$ORIG") + 1 )): SET sql_log_bin and SET PERSIST"
  lint_with "$1"
  if (( RC == 1 )) && grep -qF -- "$want" <<< "$OUT"; then pass "rejects: $1"
  else fail "rejects: $1" "exit $RC, want '$want'" "$OUT"; fi
}

# accepted LINE: lint still ends with its ok line.
accepted() {
  lint_with "$1"
  if (( RC == 0 )) && grep -q '^lint: ok' <<< "$OUT"; then pass "accepts: $1"
  else fail "accepts: $1" "exit $RC" "$OUT"; fi
}

tap_plan 15
# Exercise the clean tree without the mapfile builtin, as on macOS Bash 3.2.
if OUT=$(bash -c 'enable -n mapfile 2>/dev/null || true; source "$1"' _ "$WORK/tests/lint.sh" 2>&1) &&
   grep -q '^lint: ok' <<< "$OUT"; then
  pass "accepts untouched copy without mapfile"
else
  fail "accepts untouched copy without mapfile" "$OUT"
fi
accepted "SET v = 1; SELECT sql_log_bin = 0;"
rejected "SET sql_log_bin = 0;"
rejected "set session SQL_LOG_BIN=0;"
rejected "SET @@SESSION.sql_log_bin = 0;"
rejected "SET a = 1, sql_log_bin = 0;"
rejected "SET v = 1; SET sql_log_bin = 0;"
rejected 'SET `sql_log_bin` = 0;'
rejected "SET PERSIST max_connections = 10;"
rejected "SET PERSIST_ONLY x = 1;"
rejected "SET @@PERSIST.max_connections = 10;"
accepted "SELECT 'SET sql_log_bin = 0; SET PERSIST x = 1';"
accepted "-- SET sql_log_bin = 0;"
accepted "SELECT 1; -- SET PERSIST_ONLY x = 1"
accepted "SELECT 'it''s SET sql_log_bin = 0' AS msg;"
tap_finish
