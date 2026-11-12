#!/usr/bin/env bash
# Static check, no database: docs/mysql_partman.md names every public routine, part_config column,
# part_log column, setting key, view and option key found in sql/, and documents no routine that is gone.
# docs/testing.md names every test file in tests/ and tests/shell/.
# Usage: test-docs-reference-complete.sh   (any argument is ignored)
source "$(dirname "$0")/../lib.sh"

ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"
SQL_DIR="$ROOT/sql"
DOC="$ROOT/docs/mysql_partman.md"

NL=$'\n'
# Doc and SQL text with CR removed, so CRLF checkouts behave like LF ones.
DOC_TEXT="$(tr -d '\r' < "$DOC")"
# All SQL sources without comment lines (a -- comment line can name routines and columns).
SQL_TEXT="$(cat "$SQL_DIR"/*/*.sql | tr -d '\r' | grep -vE '^[[:space:]]*--')"
# One token per line from every heading (a heading may list several names).
HEADING_TOKENS="$(grep -E '^#{2,4} ' <<< "$DOC_TEXT" | sed -E 's/^#+ +//' | tr ' ,()' '\n\n\n\n' | grep -v '^$')"

# Column names of one table: the lines between its CREATE TABLE and the closing ") ENGINE".
table_columns() {
  tr -d '\r' < "$SQL_DIR/tables/$1.sql" \
    | sed -n '/^CREATE TABLE/,/^) *ENGINE/p' \
    | sed -E 's/^[[:space:]]+//' \
    | grep -E '^[a-z_][a-z0-9_]*[[:space:]]+[A-Za-z]' \
    | grep -vE '^(primary|unique|key|index|constraint|foreign)[[:space:]]' \
    | awk '{print $1}' | sort -u
}

# Public routine names: CREATE PROCEDURE/FUNCTION, name without a leading underscore.
routines() {
  grep -iE '^[[:space:]]*CREATE[[:space:]]+(DEFINER[[:space:]]*=[^[:space:]]+[[:space:]]+)?(PROCEDURE|FUNCTION)[[:space:]]' <<< "$SQL_TEXT" \
    | sed -E 's/^[[:space:]]*[Cc][Rr][Ee][Aa][Tt][Ee][[:space:]]+(DEFINER[[:space:]]*=[^[:space:]]+[[:space:]]+)?([Pp][Rr][Oo][Cc][Ee][Dd][Uu][Rr][Ee]|[Ff][Uu][Nn][Cc][Tt][Ii][Oo][Nn])[[:space:]]+`?([A-Za-z0-9_]+).*/\3/' \
    | grep -v '^_' | sort -u
}

# Names used as headings in the reference part (Creation up to, not including, Tables).
doc_heading_names() {
  sed -n '/^## Creation/,/^## Tables/p' <<< "$DOC_TEXT" | grep -E '^#{2,4} ' \
    | sed -E 's/^#+ +//' | tr ',' '\n' | sed -E 's/^[[:space:]]+|[[:space:]]+$//g' \
    | grep -E '^[a-z][a-z0-9_]*$' | sort -u
}

in_headings() { [[ "$NL$HEADING_TOKENS$NL" == *"$NL$1$NL"* ]]; }
in_backticks() { [[ "$DOC_TEXT" == *"\`$1\`"* ]]; }

# Is NAME documented as a routine: `name(`, `partman.name(`, or a heading naming it.
routine_documented() {
  [[ "$DOC_TEXT" == *"\`$1("* || "$DOC_TEXT" == *"\`partman.$1("* ]] && return 0
  in_headings "$1"
}

# report DESC MISSING...: one assertion; the diagnostic lists the missing names.
report() {
  local desc="$1"; shift
  if [[ $# -eq 0 ]]; then pass "$desc"; else fail "$desc" "missing: $*"; fi
}

tap_plan 9

# 1. Every public routine is documented.
mapfile -t ROUTINES < <(routines)
missing=()
for n in "${ROUTINES[@]}"; do routine_documented "$n" || missing+=("$n"); done
report "every public routine in sql/ (${#ROUTINES[@]}) is documented" "${missing[@]}"

# 2. Every part_config column is mentioned in backticks.
mapfile -t COLS < <(table_columns part_config)
missing=()
for c in "${COLS[@]}"; do in_backticks "$c" || missing+=("$c"); done
report "every part_config column (${#COLS[@]}) is mentioned" "${missing[@]}"

# 3. Every part_log column is mentioned in backticks.
mapfile -t LCOLS < <(table_columns part_log)
missing=()
for c in "${LCOLS[@]}"; do in_backticks "$c" || missing+=("$c"); done
report "every part_log column (${#LCOLS[@]}) is mentioned" "${missing[@]}"

# 4. Every setting key (seeded rows and _setting('key') calls) is mentioned.
mapfile -t SETTINGS < <({
  tr -d '\r' < "$SQL_DIR/tables/part_settings.sql" | grep -oE "^[[:space:]]*\('[a-z_]+'" | grep -oE "[a-z_]+"
  grep -oE "_setting\('[a-z_]+'\)" <<< "$SQL_TEXT" | grep -oE "'[a-z_]+'" | tr -d "'"
} | sort -u)
missing=()
for s in "${SETTINGS[@]}"; do in_backticks "$s" || missing+=("$s"); done
report "every setting key (${#SETTINGS[@]}) is mentioned" "${missing[@]}"

# 5. Every view is mentioned (backticks or heading).
mapfile -t VIEWS < <(grep -iE '^[[:space:]]*CREATE[[:space:]]+(OR[[:space:]]+REPLACE[[:space:]]+)?VIEW[[:space:]]' <<< "$SQL_TEXT" \
  | sed -E 's/^.*[Vv][Ii][Ee][Ww][[:space:]]+`?([A-Za-z0-9_]+).*/\1/' | sort -u)
missing=()
for v in "${VIEWS[@]}"; do in_backticks "$v" || in_headings "$v" || missing+=("$v"); done
report "every view (${#VIEWS[@]}) is mentioned" "${missing[@]}"

# 6. Every option key accepted by create_partition, partition_data_proc and undo_partition_proc is in backticks.
mapfile -t OPTS < <({
  # create_partition: the NOT IN ('allow_copy', ...) list in _create_partition.sql, which spans lines.
  tr -d '\r' < "$SQL_DIR/procedures/_create_partition.sql" | tr '\n' ' ' \
    | grep -oE "NOT IN \('allow_copy'(, *'[a-z_]+')+\) THEN" | head -n 1 | grep -oE "'[a-z_]+'" | tr -d "'"
  # the others: CALL _option_keys(p_options, 'a,b,c')
  grep -oE "_option_keys\(p_options, '[a-z_,]+'\)" <<< "$SQL_TEXT" | grep -oE "'[a-z_,]+'" | tr -d "'" | tr ',' '\n'
} | sort -u)
missing=()
for o in "${OPTS[@]}"; do in_backticks "$o" || missing+=("$o"); done
if (( ${#OPTS[@]} < 20 )); then missing+=("(only ${#OPTS[@]} option keys extracted)"); fi
report "every option key (${#OPTS[@]}) is mentioned" "${missing[@]}"

# 7. Reverse: a routine documented under the reference headings (or called as CALL/SELECT partman.x) still exists.
mapfile -t DOCNAMES < <({
  doc_heading_names
  grep -oE '(CALL|SELECT) +partman\.[a-z][a-z0-9_]*' <<< "$DOC_TEXT" | sed -E 's/.*partman\.//'
} | sort -u)
missing=()
for n in "${DOCNAMES[@]}"; do [[ " ${ROUTINES[*]} " == *" $n "* ]] || missing+=("$n"); done
report "every routine documented (${#DOCNAMES[@]}) exists in sql/" "${missing[@]}"

# 8. The extraction found something (an empty list would make the checks above pass for nothing).
bad=()
(( ${#ROUTINES[@]} >= 20 )) || bad+=("routines=${#ROUTINES[@]}")
(( ${#COLS[@]} >= 30 )) || bad+=("part_config columns=${#COLS[@]}")
(( ${#SETTINGS[@]} >= 5 )) || bad+=("settings=${#SETTINGS[@]}")
(( ${#VIEWS[@]} >= 2 )) || bad+=("views=${#VIEWS[@]}")
report "the extraction found routines, columns, settings and views" "${bad[@]}"

# 9. docs/testing.md names every test file: by its name, or a family row such as `test-time-epoch-*.sql` with `-milliseconds`.
TESTING_TEXT="$(tr -d '' < "$ROOT/docs/testing.md")"
missing=()
nfiles=0
for f in "$MPM_TESTS_DIR"/test-*.sql "$MPM_TESTS_DIR"/shell/test-*.sh; do
  nfiles=$((nfiles + 1))
  b="${f##*/}"; ext="${b##*.}"; stem="${b%.*}"
  [[ "$TESTING_TEXT" == *"$b"* ]] && continue
  [[ "$TESTING_TEXT" == *"\`${stem%-*}-*.$ext\`"* && "$TESTING_TEXT" == *"\`-${stem##*-}\`"* ]] && continue
  missing+=("$b")
done
(( nfiles >= 100 )) || missing+=("(only $nfiles test files found)")
report "docs/testing.md names every test file ($nfiles)" "${missing[@]}"

tap_finish
