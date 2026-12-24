#!/usr/bin/env bash
# bin/create_definer.sql run without editing the password must stop before CREATE USER: the owner has
# DELETE and DROP on *.*, so it must never get the password printed in the file.
# Usage: test-fix-definer-placeholder.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-definer-placeholder.sh <container>}"
source "$(dirname "$0")/../lib.sh"
ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"
USER_NAME=mpm_fix_owner
ACCT="'$USER_NAME'@'localhost'"
cleanup() { q "DROP USER IF EXISTS $ACCT" >/dev/null 2>&1; }
trap cleanup EXIT
cleanup

# run PASSWORD_LITERAL [SQL_MODE]: create_definer.sql with another account name and, when given, another password
# line, in a session with that sql_mode.
run() {
  local script=(-e "s/^SET @partman_owner_user = .*/SET @partman_owner_user = '$USER_NAME';/")
  [[ -n "${1:-}" ]] && script+=(-e "s/^SET @partman_owner_pass = .*/SET @partman_owner_pass = $1;/")
  { [[ -z "${2:-}" ]] || echo "SET SESSION sql_mode = '$2';"; sed "${script[@]}" "$ROOT/bin/create_definer.sql"; } | sql 2>&1
}
exists() { q "SELECT COUNT(*) FROM mysql.user WHERE User = '$USER_NAME'"; }

tap_plan 10
for case in unedited "empty:''" "null:NULL"; do
  name="${case%%:*}" value=""
  [[ "$case" == *:* ]] && value="${case#*:}"
  if out=$(run "$value"); then fail "$name password: the script fails" "$out"
  elif grep -qi 'set @partman_owner_pass before running' <<< "$out"; then pass "$name password: the script fails and says why"
  else fail "$name password: the script fails and says why" "$out"; fi
  eq "$name password: no account" "$(exists)" "0"
done
if out=$(run "" NO_BACKSLASH_ESCAPES); then fail "NO_BACKSLASH_ESCAPES: the unedited script fails" "$out"
elif grep -qi 'set @partman_owner_pass before running' <<< "$out"; then pass "NO_BACKSLASH_ESCAPES: the unedited script fails and says why"
else fail "NO_BACKSLASH_ESCAPES: the unedited script fails and says why" "$out"; fi
eq "NO_BACKSLASH_ESCAPES: no account" "$(exists)" "0"
if out=$(run "'Fix-pw-1'"); then pass "edited password: the script runs"; else fail "edited password: the script runs" "$out"; fi
eq "edited password: the account exists" "$(exists)" "1"
tap_finish
