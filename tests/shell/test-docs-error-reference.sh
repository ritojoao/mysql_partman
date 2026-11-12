#!/usr/bin/env bash
# docs/log_and_errors.md documents every error message the SQL raises to the caller. Static: reads files only,
# needs no server (the container argument the runner passes is ignored).
# Usage: test-docs-error-reference.sh [<container>]
#
# Messages come from `CALL _fail('...')` in sql/procedures/*.sql and from `SIGNAL ... MESSAGE_TEXT = 'partman: ...'`
# in sql/ (guards.sql, functions/*.sql, procedures/*.sql). Only the leading literal text counts: it is cut at the
# first quote, at a `<` placeholder, and at 25 characters. A call that starts with a variable or an IF() has
# no leading literal and is ignored. That text must appear in the doc, with line breaks read as spaces.
# A message built dynamically goes into ALLOWLIST (one prefix per line) when the doc cannot hold its literal.
source "$(dirname "$0")/../lib.sh"

ROOT="$MPM_TESTS_DIR/.."
DOC="$ROOT/docs/log_and_errors.md"

ALLOWLIST=""

tap_plan 3

# one line per file set, so a call that wraps onto the next line is still read
fail_msgs=$(cat "$ROOT"/sql/procedures/*.sql | tr -d '\r' | tr '\n' ' ' \
  | { grep -oE "CALL[[:space:]]+_fail\([[:space:]]*(CONCAT\([[:space:]]*)?'([^']|'')*" || true; } \
  | sed -E "s/^CALL[[:space:]]+_fail\([[:space:]]*(CONCAT\([[:space:]]*)?'//")
signal_msgs=$(cat "$ROOT"/sql/guards.sql "$ROOT"/sql/functions/*.sql "$ROOT"/sql/procedures/*.sql | tr -d '\r' | tr '\n' ' ' \
  | { grep -oE "SIGNAL[[:space:]]+SQLSTATE[[:space:]]+'45000'[[:space:]]+SET[[:space:]]+MESSAGE_TEXT[[:space:]]*=[[:space:]]*'partman:[[:space:]]*([^']|'')*" || true; } \
  | sed -E "s/^.*'partman:[[:space:]]*//")

# the literal of a doubled quote ('') is a single quote in the message: cut at it, as at the first quote
prefixes=$(printf '%s\n%s\n' "$fail_msgs" "$signal_msgs" \
  | sed -E "s/''.*//; s/<.*//" \
  | cut -c1-25 | sed -E 's/[[:space:]]+$//' \
  | grep -E '.{3,}' | sort -u)

doc_text=$(tr -d '\r' < "$DOC" | tr '\n' ' ' | sed -E 's/[[:space:]]+/ /g')

if [[ -n "$prefixes" ]]; then pass "message literals found in sql/"; else fail "message literals found in sql/" "none extracted"; fi
if [[ -n "$doc_text" ]]; then pass "doc text read"; else fail "doc text read" "empty $DOC"; fi

missing=""
while IFS= read -r p; do
  [[ -z "$p" ]] && continue
  if grep -qxF -- "$p" <<<"$ALLOWLIST"; then continue; fi
  if [[ "$doc_text" != *"$p"* ]]; then missing+="[$p] "; fi
done <<<"$prefixes"

eq "every error message raised in sql/ is in the doc" "$missing" ""
tap_finish
