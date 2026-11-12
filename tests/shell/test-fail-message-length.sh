#!/usr/bin/env bash
# _fail cuts every message at 128 characters (sql/procedures/_fail.sql), prefix 'partman: ' included, so a long
# message loses its tail. Static: reads files only, needs no server (the container argument is ignored).
# Usage: test-fail-message-length.sh [<container>]
#
# For each `CALL _fail(...)` in sql/procedures/*.sql the worst case length is the 9 characters of the prefix, plus
# the quoted literals (a doubled quote counts as one), plus a budget for each CONCAT argument that is not a literal:
# 64 for a name-like variable (v_col, p_table, ...), 20 for any other variable or function call. Comments are skipped.
# A call is on ALLOWLIST (one 25-character literal prefix per line) only when its real worst case is shorter than
# the budget says, with the reason in a comment next to the entry.
# MPM_LINT_ROOT overrides the repository root (to try the check on a scratch copy).
source "$(dirname "$0")/../lib.sh"

ROOT="${MPM_LINT_ROOT:-$MPM_TESTS_DIR/..}"
LIMIT=128

# Reasons go here, one comment line above each prefix. These calls are over the budget only for names at the
# 64-character limit, which is rare; the variable part comes last, so a cut loses the end of a name, not the fix
# (except where noted). Shortening them is a separate change. Do not add a call here without a reason.
ALLOWLIST=""
# the column name (up to 64) and the type come after the rule; the rule itself is whole
ALLOWLIST+=$'option epoch needs an int\n'
ALLOWLIST+=$'option time_encoder needs\n'
ALLOWLIST+=$'option uuid needs a BINAR\n'
ALLOWLIST+=$'a UNIX_TIMESTAMP layout n\n'
# the rule comes first, then the column name and the type
ALLOWLIST+=$'column type\n'
# a prefix shared by calls with a 20-character interval budget; the real value is at most about 15 characters ('999999 seconds')
ALLOWLIST+=$'interval\n'
# two column names (up to 64 each) after a short rule: the second name can be cut
ALLOWLIST+=$'ignored column\n'
ALLOWLIST+=$'no primary key:\n'
# a column name (up to 64) between two literals, then "found <method>" or the how-to-fix text: the tail can be cut
ALLOWLIST+=$'option list needs a table\n'
ALLOWLIST+=$'a LIST COLUMNS(\n'
ALLOWLIST+=$'a TIMESTAMP column needs\n'

tap_plan 3

# lengths FILE...: one line per call, "<worst case length>|<first 25 characters of the leading literal>"
lengths() {
  cat "$@" | tr -d '\r' | awk '
    function addarg(   o) {
      o = oth; gsub(/[[:space:]]/, "", o)
      if (o == "") {
        total += lit
        if (nargs == 0) key = substr(first, 1, 25)
      } else if (o ~ /^(v_col|v_column|p_column|p_table|v_table|p_schema|v_schema|p_name|v_name)$/) total += 64
      else total += 20
      if (nargs == 0 && o != "") key = ""
      nargs++; lit = 0; oth = ""; first = ""
    }
    BEGIN { RS = "\001" }
    {
      n = length($0); clean = ""; inq = 0
      for (i = 1; i <= n; i++) {            # drop "-- " comments that are outside quotes
        c = substr($0, i, 1)
        if (inq) {
          clean = clean c
          if (c == "\\") { i++; clean = clean substr($0, i, 1) }
          else if (c == "\047") {
            if (substr($0, i + 1, 1) == "\047") { i++; clean = clean "\047" }
            else inq = 0
          }
        } else if (c == "\047") { inq = 1; clean = clean c }
        else if (c == "-" && substr($0, i + 1, 1) == "-" && substr($0, i + 2, 1) ~ /[ \t\n]/) {
          while (i <= n && substr($0, i, 1) != "\n") i++
          clean = clean "\n"
        } else clean = clean c
      }
      rest = clean
      while (match(rest, /CALL[ \t\n]+_fail\(/) > 0) {
        s = substr(rest, RSTART + RLENGTH); rest = s
        if (match(s, /^[ \t\n]*CONCAT\(/)) s = substr(s, RLENGTH + 1)
        depth = 1; inq = 0; lit = 0; oth = ""; first = ""; total = 9; nargs = 0; key = ""; done = 0
        m = length(s)
        for (i = 1; i <= m && !done; i++) {
          c = substr(s, i, 1)
          if (inq) {
            if (c == "\\") { i++; lit++; first = first substr(s, i, 1) }
            else if (c == "\047") {
              if (substr(s, i + 1, 1) == "\047") { i++; lit++; first = first "\047" }
              else inq = 0
            } else { lit++; first = first c }
          } else if (c == "\047") inq = 1
          else if (c == "(") { depth++; oth = oth c }
          else if (c == ")") { depth--; if (depth == 0) { addarg(); done = 1 } else oth = oth c }
          else if (c == "," && depth == 1) addarg()
          else oth = oth c
        }
        printf "%d|%s\n", total, key
      }
    }'
}

msgs=$(lengths "$ROOT"/sql/procedures/*.sql)
if [[ -n "$msgs" ]]; then pass "CALL _fail messages found in sql/procedures"; else fail "CALL _fail messages found in sql/procedures" "none extracted"; fi

over=""
while IFS='|' read -r len key; do
  [[ -z "$len" ]] && continue
  key="${key%"${key##*[![:space:]]}"}"
  if (( len > LIMIT )); then
    if [[ -n "$key" ]] && grep -qxF -- "$key" <<<"$ALLOWLIST"; then continue; fi
    over+="[$len: $key] "
  fi
done <<<"$msgs"
eq "no _fail message is over $LIMIT characters at worst case" "$over" ""

# the check itself: a 140-character literal must be caught, a short call with a column variable must not
probe=$(mktemp)
trap 'rm -f "$probe"' EXIT
{
  printf "CALL _fail('%0140d');\n" 0
  printf "CALL _fail(CONCAT('short ', v_col, -- a comment, with a comma\n '; ok'));\n"
} > "$probe"
probe_out=$(lengths "$probe" | cut -d'|' -f1 | tr '\n' ' ')
eq "the length check measures a long literal and a CONCAT with a column variable" "$probe_out" "149 83 "
tap_finish
