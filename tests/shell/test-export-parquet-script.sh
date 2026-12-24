#!/usr/bin/env bash
# bin/export_parquet.sh against stub clients (the script takes them from $DUCKDB and $MYSQL, and from the PATH):
# invalid arguments, the refusal of a password on the command line, --dry-run (nothing runs, nothing is written),
# a missing duckdb or mysql client (exit codes 3 and 4), and a complete run with stubs (the record_export call and
# the credentials kept out of the arguments). Needs no server, no duckdb and no container.
# Usage: test-export-parquet-script.sh <container>   (unused)
source "$(dirname "$0")/../lib.sh"
ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"
SCRIPT="$ROOT/bin/export_parquet.sh"
BASH_BIN="$(command -v bash)"

TW="$(mktemp -d)"
trap 'rm -rf "$TW"' EXIT
export TW

# Stubs: duckdb logs the SQL it reads on stdin to $TW/duck.log and answers 7 to the count; mysql logs its arguments.
mkdir -p "$TW/bin-both" "$TW/bin-duck" "$TW/bin-none"
# bin-none: only the basic tools the script needs (an empty PATH would hide cat and awk too).
for t in cat awk mkdir rm tail tr mktemp dirname; do
  src="$(command -v "$t" || true)"
  [[ -z "$src" ]] || printf '#!%s\nexec %s "$@"\n' "$BASH_BIN" "$src" > "$TW/bin-none/$t"
  [[ -z "$src" ]] || chmod +x "$TW/bin-none/$t"
done
cat > "$TW/bin-both/duckdb" <<'STUB'
#!/usr/bin/env bash
sql="$(cat)"
printf '%s\n---\n' "$sql" >> "$TW/duck.log"
case "$sql" in *"count(*)"*) echo 7 ;; esac
STUB
cat > "$TW/bin-both/mysql" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$TW/mysql.log"
STUB
# env is not on the stub PATH: point the shebang at bash. Not sed -i, which differs between GNU and BSD (macOS).
for f in "$TW/bin-both/duckdb" "$TW/bin-both/mysql"; do
  { echo "#!$BASH_BIN"; tail -n +2 "$f"; } > "$f.tmp" && mv -- "$f.tmp" "$f"
done
chmod +x "$TW/bin-both/duckdb" "$TW/bin-both/mysql"
cp "$TW/bin-both/duckdb" "$TW/bin-duck/duckdb"

# run PATHDIR ARGS...: run the script with PATH=PATHDIR; stdout in $OUT, stderr in $ERR, status in $RC.
run() {
  local p="$1"; shift
  [[ -n "$p" ]] || p="$TW/bin-none"   # "" = a PATH with the basic tools but no duckdb and no mysql
  rm -f "$TW/duck.log" "$TW/mysql.log"
  RC=0
  OUT="$(PATH="$p:$TW/bin-none" "$BASH_BIN" "$SCRIPT" "$@" 2>"$TW/stderr")" || RC=$?
  ERR="$(cat "$TW/stderr")"
}

eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "have: $2" "want: $3"; fi; }
has() { if grep -qF -- "$3" <<< "$2"; then pass "$1"; else fail "$1" "have: $2" "want to contain: $3"; fi; }
hasnt() { if grep -qF -- "$3" <<< "$2"; then fail "$1" "have: $2" "want not to contain: $3"; else pass "$1"; fi; }

tap_plan 30
GOOD=(--table app.events --partition p20260101 --target "$TW/out")

# arguments
run "" ; eq "no arguments: usage error" "$RC" 2
run "" --table app.events --partition p1; eq "missing --target: usage error" "$RC" 2
run "" --partition p1 --target /x; eq "missing --table: usage error" "$RC" 2
run "" --table app.events --target /x; eq "missing --partition: usage error" "$RC" 2
run "" --table events --partition p1 --target /x; eq "table without schema: usage error" "$RC" 2
run "" --table 'app.ev"ents' --partition p1 --target /x; eq "quote in the table: usage error" "$RC" 2
run "" "${GOOD[@]}" --port abc; eq "non numeric port: usage error" "$RC" 2
run "" "${GOOD[@]}" --dry-run=1; dv="$RC"; [[ "$ERR" == *"--dry-run takes no value"* ]] || dv="no message"
run "" "${GOOD[@]}" --bogus; eq "unknown option and --dry-run=VALUE: usage error (2 2)" "$RC $dv" "2 2"
run "" "${GOOD[@]}" extra; eq "positional argument: usage error" "$RC" 2
run "" --table app.events --partition p1 --target "s3-eu-west-1://b/p"; eq "s3-region target: usage error" "$RC" 2
run "" "${GOOD[@]}" --defaults-file "$TW/missing.cnf"; eq "defaults file not found: exit 1" "$RC" 1
run "" --help; eq "--help exits 0" "$RC" 0

# password on the command line
run "" "${GOOD[@]}" --password secret; eq "--password: usage error" "$RC" 2
has "--password: message names the alternatives" "$ERR" "--defaults-file or MYSQL_PWD"
run "" "${GOOD[@]}" --password=secret; eq "--password=: usage error" "$RC" 2
run "" "${GOOD[@]}" -psecret; eq "-p: usage error" "$RC" 2

# dry run: no tools needed, nothing executed, nothing written
run "$TW/bin-both" "${GOOD[@]}" --dry-run
eq "dry run: exit 0" "$RC" 0
has "dry run: prints the output file" "$OUT" "$TW/out/app.events_p20260101.parquet"
has "dry run: prints the record_export step" "$OUT" "partman.record_export('app.events', 'p20260101'"
eq "dry run: duckdb not run" "$([[ -f "$TW/duck.log" ]] && echo ran || echo no)" "no"
eq "dry run: target not created" "$([[ -e "$TW/out" ]] && echo yes || echo no)" "no"

# missing tools
run "" "${GOOD[@]}"
eq "no duckdb (empty PATH): exit 3" "$RC" 3
has "no duckdb: clear message" "$ERR" "duckdb not found"
run "$TW/bin-duck" "${GOOD[@]}"
eq "no mysql client: exit 4" "$RC" 4

# complete run with stubs
printf '[client]\nuser=exporter\npassword=s3cret\nhost=db.example\n' > "$TW/my.cnf"
run "$TW/bin-both" "${GOOD[@]}" --defaults-file "$TW/my.cnf"
eq "stub run: exit 0" "$RC" 0
has "stub run: record_export with the row count read back" "$(cat "$TW/mysql.log" 2>/dev/null)" "\"rows\": 7"
hasnt "stub run: the password is not in the mysql arguments" "$(cat "$TW/mysql.log" 2>/dev/null)" "s3cret"
has "stub run: mysql gets the option file" "$(cat "$TW/mysql.log" 2>/dev/null)" "--defaults-file=$TW/my.cnf"
has "stub run: COPY to the parquet file with zstd" "$(cat "$TW/duck.log" 2>/dev/null)" "COMPRESSION zstd"
has "stub run: the host comes from the option file" "$(cat "$TW/duck.log" 2>/dev/null)" "host=db.example"

tap_finish
