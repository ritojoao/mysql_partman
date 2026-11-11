#!/usr/bin/env bash
# docs/log_and_errors.md lists every part_log action the SQL writes, and no action that is gone. Static: reads
# files only, needs no server (the container argument the runner passes is ignored).
# Usage: test-docs-log-reference.sh [<container>]
#
# Action literals are the second argument of `CALL _log(` and `CALL _exec(` in sql/procedures/*.sql, a
# single-quoted word. A call that passes a variable is ignored. Today only `_exec` does, and it forwards
# its own parameter p_action to `_log`, whose value is the literal of each `CALL _exec(` caller.
# Every other writer passes a literal.
source "$(dirname "$0")/../lib.sh"

ROOT="$MPM_TESTS_DIR/.."
DOC="$ROOT/docs/log_and_errors.md"

tap_plan 4

src_actions=$(cat "$ROOT"/sql/procedures/*.sql | tr -d '\r' \
  | grep -E 'CALL[[:space:]]+_(log|exec)[[:space:]]*\(' \
  | sed -nE "s/.*CALL[[:space:]]+_(log|exec)[[:space:]]*\([^,]*,[[:space:]]*'([A-Za-z_][A-Za-z0-9_]*)'.*/\2/p" \
  | sort -u)

# first table of the section "part_log actions and statuses": rows that start with | `action` |
doc_actions=$(tr -d '\r' < "$DOC" | awk '
  /^## /           { insec = ($0 == "## part_log actions and statuses"); intable = 0; next }
  insec && /^\| `[a-z_]+` \|/ { intable = 1; s = $0; sub(/^\| `/, "", s); sub(/`.*/, "", s); print s; next }
  insec && intable { exit }
' | sort -u)

if [[ -n "$src_actions" ]]; then pass "action literals found in sql/procedures"; else fail "action literals found in sql/procedures" "none extracted"; fi
if [[ -n "$doc_actions" ]]; then pass "actions found in the doc table"; else fail "actions found in the doc table" "none extracted from $DOC"; fi
eq "every action written in sql/ is in the doc" "$(comm -23 <(echo "$src_actions") <(echo "$doc_actions") | tr '\n' ' ')" ""
eq "every action in the doc is still written in sql/" "$(comm -13 <(echo "$src_actions") <(echo "$doc_actions") | tr '\n' ' ')" ""
tap_finish
