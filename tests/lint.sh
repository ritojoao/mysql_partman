#!/usr/bin/env bash
# Static checks of the project's SQL rules. No database needed. Prints file:line: message, exits 1 on any violation.
#   tests/lint.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

BAD=0
fail() { echo "$1:$2: $3"; BAD=$((BAD + 1)); }

# sql/header.sql is a comment/SET preamble, not an object file. build.sh emits everything else
# under sql/ (tables, guards, functions, procedures, views, events); those are linted as objects.
# Use a redirected loop so Bash 3.2 can read the paths and BAD stays in this shell.
count=0
while IFS= read -r f; do
  count=$((count + 1))
  base="$(basename "$f" .sql)"

  # Rule: first non-blank, non-comment line is a DROP ... IF EXISTS (or an idempotent CREATE for tables, views, events)
  read -r first_no first_line < <(awk '
    /^[[:space:]]*$/ { next }
    /^[[:space:]]*--/ { next }
    { print NR, $0; exit }' "$f" | sed 's/^\([0-9]*\) /\1 /') || true
  if [[ -z "${first_no:-}" ]]; then
    fail "$f" 1 "no statements"
  else
    obj=""
    if [[ "$first_line" =~ ^DROP\ (PROCEDURE|FUNCTION|VIEW|EVENT|TABLE|TRIGGER)\ IF\ EXISTS\ +\`?([A-Za-z0-9_]+) ]]; then
      obj="${BASH_REMATCH[2]}"
    elif [[ "$first_line" =~ ^CREATE\ TABLE\ IF\ NOT\ EXISTS\ +\`?([A-Za-z0-9_]+) ]]; then
      obj="${BASH_REMATCH[1]}"
    elif [[ "$first_line" =~ ^CREATE\ OR\ REPLACE\ VIEW\ +\`?([A-Za-z0-9_]+) ]]; then
      obj="${BASH_REMATCH[1]}"
    elif [[ "$first_line" =~ ^CREATE\ EVENT\ IF\ NOT\ EXISTS\ +\`?([A-Za-z0-9_]+) ]]; then
      obj="${BASH_REMATCH[1]}"
    else
      fail "$f" "$first_no" "first statement must be DROP <object> IF EXISTS (or CREATE TABLE/EVENT IF NOT EXISTS, CREATE OR REPLACE VIEW)"
    fi
    # Rule: file name matches the object it defines (guards.sql, which defines _guard, is the one exception)
    if [[ -n "$obj" && "$obj" != "$base" && "$f" != "sql/guards.sql" ]]; then
      fail "$f" "$first_no" "file defines '$obj' but is named '$base.sql'"
    fi
  fi

  # Rule: DELIMITER $$ and DELIMITER ; balanced, file does not end inside $$
  open=$(grep -c -E '^DELIMITER \$\$[[:space:]]*$' "$f" || true)
  close=$(grep -c -E '^DELIMITER ;[[:space:]]*$' "$f" || true)
  if [[ "$open" -ne "$close" ]]; then
    fail "$f" 1 "DELIMITER \$\$ ($open) and DELIMITER ; ($close) are not balanced"
  fi
  last_delim=$(grep -E '^DELIMITER ' "$f" | tail -n 1 || true)
  if [[ "$last_delim" == 'DELIMITER $$'* ]]; then
    fail "$f" "$(grep -n -E '^DELIMITER ' "$f" | tail -n 1 | cut -d: -f1)" "file ends inside DELIMITER \$\$"
  fi

  # Rule: no DEFINER clause. Comments and string literals are skipped: maintenance_event_definition builds the
  # text 'DEFINER = ...' for a statement the user runs by hand, which is not a DEFINER in the installed objects.
  while read -r n; do
    fail "$f" "$n" "DEFINER is added by build.sh --definer, never written in sql/"
  done < <(awk '
    /^[[:space:]]*--/ { next }
    {
      s = $0
      gsub(/'"'"'([^'"'"']|'"'"''"'"')*'"'"'/, "", s)
      gsub(/"([^"]|"")*"/, "", s)
      sub(/--.*$/, "", s)
      if (toupper(s) ~ /DEFINER/) print NR
    }' "$f")

  # Rule: no SET GLOBAL / SET @@GLOBAL
  while IFS=: read -r n _; do
    fail "$f" "$n" "SET GLOBAL is not allowed"
  done < <(grep -n -i -E 'SET[[:space:]]+(@@GLOBAL|GLOBAL)\b' "$f" || true)

  # Rule: no SET sql_log_bin / SET PERSIST / SET PERSIST_ONLY (docs/architecture.md: nothing that needs SUPER). Covers
  # SET [SESSION|LOCAL|@@SESSION.|@@]sql_log_bin and a multi-assignment (SET a = 1, sql_log_bin = 0). Comments and
  # string literals are skipped like in the DEFINER rule. The sql_log_bin pattern is tested per statement (split on ;).
  while read -r n; do
    fail "$f" "$n" "SET sql_log_bin and SET PERSIST[_ONLY] are not allowed (they need SUPER or a privileged account)"
  done < <(awk '
    /^[[:space:]]*--/ { next }
    {
      s = $0
      gsub(/'"'"'([^'"'"']|'"'"''"'"')*'"'"'/, "", s)
      gsub(/"([^"]|"")*"/, "", s)
      sub(/--.*$/, "", s)
      gsub(/`/, "", s)
      s = tolower(s)
      hit = 0
      k = split(s, p, ";")
      for (i = 1; i <= k; i++)
        if (p[i] ~ /(^|[^a-z0-9_$@])set[[:space:]]+(.*[^a-z0-9_$])?sql_log_bin[[:space:]]*:?=/) hit = 1
      if (hit ||
          s ~ /(^|[^a-z0-9_$@])set[[:space:]]+persist(_only)?[^a-z0-9_]/ ||
          s ~ /@@persist(_only)?[[:space:]]*\./) print NR
    }' "$f")

  # Rule: SIGNAL SQLSTATE only in _fail.sql, or MESSAGE_TEXT starts with 'partman: (message may be on the next line)
  if [[ "$f" != "sql/procedures/_fail.sql" ]]; then
    while IFS=' ' read -r n bad; do
      [[ -n "$n" ]] && fail "$f" "$n" "SIGNAL SQLSTATE message must start with 'partman: (or use _fail)"
    done < <(awk '
      /^[[:space:]]*--/ { next }
      /SIGNAL[[:space:]]+SQLSTATE/ && !/RESIGNAL/ {
        s = $0; n = NR
        if (s !~ /MESSAGE_TEXT/ || s ~ /MESSAGE_TEXT[[:space:]]*=[[:space:]]*$/) { if ((getline nxt) > 0) s = s " " nxt }
        if (s !~ /MESSAGE_TEXT[[:space:]]*=[[:space:]]*'"'"'partman: /) print n, 1
      }' "$f")
  fi

  # Rule: _fail('...') literal must not start with partman: (the procedure adds the prefix)
  while IFS=: read -r n _; do
    fail "$f" "$n" "_fail message must not start with 'partman:' (double prefix)"
  done < <(grep -n -E "_fail\([[:space:]]*'partman:" "$f" || true)
done < <(find sql -type f -name '*.sql' ! -path 'sql/header.sql' | LC_ALL=C sort)

# Rule: every update script refuses to run twice. bin/check-update-guard.sh strips the SQL comments and looks for the
# real guard (SIGNAL ... 'partman: update P--V already applied' and the CALL _guard(); that runs it); a script that is
# only DO 0; has nothing to guard.
for u in updates/*.sql; do
  [[ -e "$u" ]] || continue
  if ! msg="$(bash bin/check-update-guard.sh "$u")"; then
    fail "$u" 1 "update script has no 'already applied' guard outside comments (${msg#"$u": })"
  fi
done

if [[ "$BAD" -gt 0 ]]; then
  echo "lint: $BAD violation(s)" >&2
  exit 1
fi
echo "lint: ok ($count files)"
