#!/usr/bin/env bash
# Checks that an update script refuses to run twice, without a database.
#   bin/check-update-guard.sh updates/mysql_partman--P--V.sql
# Exit 0 when the script is a placeholder (its only statement is DO 0;) or has a real guard; exit 1 with a
# message otherwise. A real guard is, outside SQL comments and string literals:
#   SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'partman: update P--V already applied'
# naming the P--V of the file name, and a CALL _guard(); that runs the procedure holding it. The comments are
# stripped first (-- and # to the end of the line, /* ... */), so a comment that mentions the phrase does not count.
set -euo pipefail

[[ $# -eq 1 && -f "$1" ]] || { echo "usage: check-update-guard.sh updates/mysql_partman--P--V.sql" >&2; exit 2; }

f="$1"
name="$(basename "$f" .sql)"
ver="${name#mysql_partman--}"
if [[ "$ver" == "$name" || "$ver" != *--* ]]; then
  echo "$f: file name is not mysql_partman--P--V.sql"
  exit 1
fi

# The file without comments. The scanner keeps '...', "..." and `...` literals whole, so a -- inside the guard
# message (P--V has no space after it) is not taken for a comment; -- starts a comment only before a blank or at the
# end of the line, as in MySQL.
strip_comments() {
  tr -d '\r' < "$1" | awk -v sq="'" -v dq='"' -v bq='`' '
    BEGIN { inblock = 0; q = "" }
    {
      line = $0; out = ""; n = length(line)
      for (i = 1; i <= n; i++) {
        c = substr(line, i, 1); d = substr(line, i, 2)
        if (inblock) { if (d == "*/") { inblock = 0; i++ } ; continue }
        if (q != "") {
          out = out c
          if (c == "\\" && q != bq) { out = out substr(line, i + 1, 1); i++ }
          else if (c == q) q = ""
          continue
        }
        if (d == "/*") { inblock = 1; i++; continue }
        if (c == sq || c == dq || c == bq) { q = c; out = out c; continue }
        if (d == "--" && (i + 2 > n || substr(line, i + 2, 1) ~ /[ \t]/)) break
        if (c == "#") break
        out = out c
      }
      print out
    }'
}

code="$(strip_comments "$f")"
# one line, whitespace squeezed, so that a statement split over lines still matches
flat="$(tr '\n\t' '  ' <<< "$code" | tr -s ' ')"

trimmed="${flat# }"
trimmed="${trimmed% }"
if [[ "$trimmed" == "DO 0;" ]]; then
  exit 0  # placeholder: it changes nothing, so there is nothing to guard
fi

signal="SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'partman: update $ver already applied'"
if [[ "$flat" != *"$signal"* ]]; then
  echo "$f: no guard that raises 'partman: update $ver already applied' (SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = ...) outside comments"
  exit 1
fi
if ! grep -q -E '^[[:space:]]*CALL[[:space:]]+_guard\(\)[[:space:]]*;' <<< "$code"; then
  echo "$f: the guard is never run (no CALL _guard(); outside comments)"
  exit 1
fi
exit 0
