#!/usr/bin/env bash
# bin/export_parquet.sh with stub clients: the file name carries the schema, so same-named tables of two schemas do
# not replace each other's file; a password with a space, quotes or a backslash is quoted in the DuckDB connection
# string; a failing duckdb does not get the password printed. Needs no server, no duckdb and no container.
# Usage: test-fix-shell-parquet.sh <container>   (unused)
source "$(dirname "$0")/../lib.sh"
ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"
SCRIPT="$ROOT/bin/export_parquet.sh"
TW="$(mktemp -d)"
trap 'rm -rf "$TW"' EXIT
export TW

# duckdb: keeps the SQL it reads, "writes" the file of COPY with the database of ATTACH, answers 1 to the count.
# With $TW/duckfail it fails and repeats the statement it read, as a parser error does.
cat > "$TW/duckdb" <<'STUB'
#!/usr/bin/env bash
sql="$(cat)"
printf '%s\n' "$sql" >> "$TW/duck.log"
if [[ -f "$TW/duckfail" ]]; then echo "Parser Error: $sql"; printf 'cannot connect with %s\n' "$MYSQL_PWD"; exit 1; fi
case "$sql" in
  *"count(*)"*) echo 1 ;;
  *COPY*) f="${sql##* TO \'}"; f="${f%%\'*}"; db="${sql##*database=}"; printf '%s\n' "${db%%\'*}" > "$f" ;;
esac
STUB
printf '#!/usr/bin/env bash\nexit 0\n' > "$TW/mysql"
chmod +x "$TW/duckdb" "$TW/mysql"

run() { # bash password args...
  local b="$1" pw="$2"; shift 2
  rm -f "$TW/duck.log"
  RC=0
  OUT="$(MYSQL_PWD="$pw" DUCKDB="$TW/duckdb" MYSQL="$TW/mysql" "$b" "$SCRIPT" "$@" 2>&1)" || RC=$?
  ATTACH="$(grep '^ATTACH' "$TW/duck.log" 2>/dev/null)"
}

tap_plan 9

run bash pw --table tenant_a.events --partition p1 --target "$TW/out"
run bash pw --table tenant_b.events --partition p1 --target "$TW/out"
eq "tenant_a keeps its file" "$(cat "$TW/out/tenant_a.events_p1.parquet" 2>/dev/null)" "tenant_a"
eq "tenant_b has its own file" "$(cat "$TW/out/tenant_b.events_p1.parquet" 2>/dev/null)" "tenant_b"

# the password, on the default bash and on /bin/bash (3.2 on macOS)
pw='ab c"d\e'\''f'
for b in bash /bin/bash; do
  run "$b" "$pw" --table app.events --partition p1 --target "$TW/out"
  eq "$b: the password is one quoted value, the quote doubled for SQL" "$ATTACH" \
    "ATTACH 'host=127.0.0.1 port=3306 user=root passwd=\"ab c\\\"d\\\\e''f\" database=app' AS src (TYPE mysql, READ_ONLY);"
done
run bash "" --table app.events --partition p1 --target "$TW/out"
eq "an empty password is an empty quoted value" "${ATTACH#*user=root }" "passwd=\"\" database=app' AS src (TYPE mysql, READ_ONLY);"

: > "$TW/duckfail"
for b in bash /bin/bash; do
  run "$b" "$pw" --table app.events --partition p1 --target "$TW/out"
  eq "$b: failing duckdb: exit 1" "$RC" 1
  if [[ "$OUT" == *'ab c'* || "$OUT" == *'\e'* ]]; then fail "$b: the password is not printed" "$OUT"
  else pass "$b: the password is not printed"; fi
done

tap_finish
