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

tap_plan 14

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
TESTING_TEXT="$(tr -d '
' < "$ROOT/docs/testing.md")"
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

# 10. The 0.8.0--0.9.0 update script carries the same server version message as sql/guards.sql.
MSG='requires MySQL 8.0+ or MariaDB 10.11+'
MSG2='install needs a sql_mode without ORACLE and NO_BACKSLASH_ESCAPES'
# Unquoted on purpose: each $(...) adds one word (the missing file) or nothing.
# shellcheck disable=SC2046
report "the 0.8.0--0.9.0 update script has the server version guard of guards.sql" \
  $(grep -q "$MSG" "$SQL_DIR/guards.sql" || echo "guards.sql") \
  $(grep -q "$MSG" "$ROOT/updates/mysql_partman--0.8.0--0.9.0.sql" || echo "update-script")
# shellcheck disable=SC2046
report "the sql_mode guard message is in guards.sql, the update script and docs/log_and_errors.md" \
  $(grep -qF "$MSG2" "$SQL_DIR/guards.sql" || echo "guards.sql") \
  $(grep -qF "$MSG2" "$ROOT/updates/mysql_partman--0.8.0--0.9.0.sql" || echo "update-script") \
  $(tr '\n' ' ' < "$ROOT/docs/log_and_errors.md" | tr -s ' ' | grep -qF "$MSG2" || echo "log_and_errors.md")

# 10b. docs/mariadb.md states the test file counts that exist: "N files: A in `tests/*.sql` and B in `tests/shell/*.sh`".
mdb_line="$(tr '\n' ' ' < "$ROOT/docs/mariadb.md" | tr -s ' ' | grep -oE '\(?[0-9]+ files: [0-9]+ in `tests/\*\.sql` and [0-9]+ in `tests/shell/\*\.sh`' | head -n 1)"
mapfile -t mdb_nums < <(grep -oE '[0-9]+' <<< "${mdb_line//tests\/shell/}" | head -n 3)
n_sql=$(ls "$MPM_TESTS_DIR"/test-*.sql | wc -l | tr -d ' ')
n_sh=$(ls "$MPM_TESTS_DIR"/shell/test-*.sh | wc -l | tr -d ' ')
bad=()
[[ -n "$mdb_line" ]] || bad+=("(count sentence not found)")
[[ "${mdb_nums[0]:-}" == "$((n_sql + n_sh))" ]] || bad+=("total ${mdb_nums[0]:-?} != $((n_sql + n_sh))")
[[ "${mdb_nums[1]:-}" == "$n_sql" ]] || bad+=("tests/*.sql ${mdb_nums[1]:-?} != $n_sql")
[[ "${mdb_nums[2]:-}" == "$n_sh" ]] || bad+=("tests/shell/*.sh ${mdb_nums[2]:-?} != $n_sh")
report "docs/mariadb.md states the test file counts ($((n_sql + n_sh)))" "${bad[@]}"

# 11. The parameter names in the CALL partman.x(p_a, p_b) lines of the doc match the IN/OUT/INOUT parameters
# declared in the CREATE PROCEDURE header of sql/procedures/x.sql, in order. Calls with literals are skipped.
declared_params() {
  tr -d '
' < "$SQL_DIR/procedures/$1.sql" | grep -vE '^[[:space:]]*--' | awk '
    started == 0 && /CREATE[[:space:]]+(DEFINER[[:space:]]*=[^[:space:]]+[[:space:]]+)?PROCEDURE/ { started = 1; sub(/^.*PROCEDURE[[:space:]]+[`A-Za-z0-9_]+/, "") }
    started == 1 {
      for (i = 1; i <= length($0); i++) {
        c = substr($0, i, 1)
        if (c == "(") depth++
        else if (c == ")") { depth--; if (depth == 0) { print substr($0, 1, i); exit } }
      }
      print
    }' | grep -oE '(IN|OUT|INOUT)[[:space:]]+p_[a-z_]+' | awk '{print $2}' | paste -sd, -
}
missing=()
ncalls=0
while IFS= read -r line; do
  name="${line#CALL partman.}"; name="${name%%(*}"
  args="${line#*(}"; args="${args%);}"; args="${args// /}"
  ncalls=$((ncalls + 1))
  [[ -f "$SQL_DIR/procedures/$name.sql" ]] || { missing+=("$name (no sql/procedures/$name.sql)"); continue; }
  decl="$(declared_params "$name")"
  [[ "$args" == "$decl" ]] || missing+=("$name (doc: $args, declared: $decl)")
done < <(grep -E '^CALL partman\.[a-z_]+\(((p_[a-z_]+(, *)?)+)\);' <<< "$DOC_TEXT" | sed -E 's/\);.*/);/')
(( ncalls >= 10 )) || missing+=("(only $ncalls CALL lines found)")
report "doc CALL signatures ($ncalls) use the declared parameter names" "${missing[@]}"

# 12. The default of each part_config column in the doc table matches the DEFAULT in sql/tables/part_config.sql
# (numeric and string defaults; a doc cell may continue after the default, as in `1 (0 before 0.3.0)`).
missing=()
ncmp=0
# The part_config column table: from "One row per managed table" up to the next heading.
PC_DOC="$(sed -n '/^One row per managed table\./,/^### part_settings/p' <<< "$DOC_TEXT")"
while IFS='|' read -r col sqldef; do
  row="$(grep -E "^\| \`$col\` \|" <<< "$PC_DOC" | head -n 1)"
  if [[ -z "$row" ]]; then missing+=("$col (no doc row)"); continue; fi
  cell="$(awk -F'|' '{print $4}' <<< "$row" | tr -d '`"'"'" | sed -E 's/^ +| +$//g')"
  ncmp=$((ncmp + 1))
  [[ "$cell" == "$sqldef" || "$cell" == "$sqldef "* ]] || missing+=("$col (doc: $cell, sql: $sqldef)")
done < <(tr -d '\r' < "$SQL_DIR/tables/part_config.sql" | sed -n '/^CREATE TABLE/,/^) *ENGINE/p' \
  | sed -E "s/^[[:space:]]*([a-z_][a-z0-9_]*)[[:space:]].*[[:space:]]DEFAULT[[:space:]]+('[^']*'|[0-9]+)([[:space:],].*)?$/\1|\2/" \
  | grep -E '^[a-z_][a-z0-9_]*\|' | tr -d "'")
(( ncmp >= 10 )) || missing+=("(only $ncmp columns compared)")
report "part_config defaults in the doc table match sql/tables/part_config.sql ($ncmp)" "${missing[@]}"

tap_finish
