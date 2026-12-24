#!/usr/bin/env bash
# bin/export_parquet.sh against a real DuckDB (mysql extension) and a real server: an archive table with 1000 rows of
# mixed types (INT, BIGINT, DATETIME(6), DECIMAL, utf8mb4 with accents, TEXT, NULLs) goes to a Parquet file, the file
# is read back with duckdb and partman.record_export leaves the manifest row verified with the right row count.
# Needs duckdb on the PATH (or $DUCKDB), the extension mysql (INSTALL mysql downloads it from extensions.duckdb.org),
# a mysql/mariadb client on this machine and a server reachable from here: $MPM_HOST/$MPM_PORT (run-local.sh) or the
# IP of the container $C. Without any of these the checks that need them are SKIPPED (the plan stays complete).
# Usage: test-export-parquet-real.sh <container>   (PW in the environment)
source "$(dirname "$0")/../lib.sh"
ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"
SCRIPT="$ROOT/bin/export_parquet.sh"
DUCK="${DUCKDB:-duckdb}"
CLIENT="${MPM_CLIENT:-mysql}"
TW="$(mktemp -d)"
trap 'rm -rf "$TW"' EXIT

N=14
tap_plan $N
skip_rest() { # n_already_reported reason
  local i; for ((i = $1; i < N; i++)); do skip "export_parquet real check $((i + 1))" "$2"; done
  tap_finish; exit 0
}
eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "have: $2" "want: $3"; fi; }

# 1. the dry run for an S3 target needs no tool: the plan names the s3 URI and the script says where the credentials come from
plan="$(PATH="$PATH" bash "$SCRIPT" --table t.ev --partition p20261110 --target s3://bkt/pre --dry-run 2>&1)"
eq "s3 dry run: COPY goes to the s3:// file" "$(grep -c "TO 's3://bkt/pre/t.ev_p20261110.parquet' (FORMAT parquet" <<< "$plan")" 1
eq "s3 target: httpfs and the AWS credential chain" \
  "$(grep -c 'INSTALL httpfs; LOAD httpfs; CREATE SECRET (TYPE s3, PROVIDER credential_chain)' "$SCRIPT")" 1
eq "s3 target: the header documents the AWS_* variables" "$(grep -c 'AWS_ACCESS_KEY_ID' "$SCRIPT")" 1

# 2. prerequisites
if ! command -v "$DUCK" >/dev/null 2>&1; then skip_rest 3 "duckdb not on the PATH"; fi
if ! command -v "$CLIENT" >/dev/null 2>&1; then skip_rest 3 "no $CLIENT client on this machine"; fi
if ! echo "INSTALL mysql; LOAD mysql;" | "$DUCK" >"$TW/ext.out" 2>&1; then skip_rest 3 "duckdb mysql extension not installable: $(head -c 200 "$TW/ext.out" | tr '\n' ' ')"; fi
if [[ -n "${MPM_HOST:-}" ]]; then H="$MPM_HOST"; P="${MPM_PORT:-3306}"; U="${MPM_USER:-root}"
else
  H="$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "${C:-none}" 2>/dev/null)"; P=3306; U=root
fi
if [[ -z "$H" ]] || ! (exec 3<>"/dev/tcp/$H/$P") 2>/dev/null; then skip_rest 3 "server not reachable from this machine (host '$H')"; fi
pass "duckdb $("$DUCK" --version 2>&1 | head -n 1 | cut -c1-40) with the mysql extension; server at $H:$P"

# a mariadb client verifies the server certificate by default: use a wrapper that skips it when the client knows the flag
{
  printf '#!/usr/bin/env bash\n'
  if "$CLIENT" --help 2>/dev/null | grep -q 'skip-ssl-verify-server-cert'; then printf 'exec %q --skip-ssl-verify-server-cert "$@"\n' "$(command -v "$CLIENT")"
  else printf 'exec %q "$@"\n' "$(command -v "$CLIENT")"; fi
} > "$TW/mysql-wrap"
chmod +x "$TW/mysql-wrap"

# 3. data: an archive table left by retention
q "CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME(6) NOT NULL, qty INT, amount DECIMAL(12,4),
     name VARCHAR(60) CHARACTER SET utf8mb4, note TEXT, PRIMARY KEY (id, created_at))"
q "SET timestamp = UNIX_TIMESTAMP('2026-11-10 12:00:00');
   CALL partman.create_partition('t.ev', 'created_at', '1 day', '{\"premake\": 3, \"retention\": \"2 day\", \"retention_keep_table\": true}')"
q "INSERT INTO t.ev (created_at, qty, amount, name, note)
   SELECT TIMESTAMP('2026-11-10 00:00:00.000000') + INTERVAL (n*77) SECOND + INTERVAL n MICROSECOND,
          IF(n%10=0, NULL, n*3), IF(n%7=0, NULL, n*1.2345),
          IF(n%5=0, NULL, CONCAT('caf', CONVERT(UNHEX('C3A9') USING utf8mb4), ' ', n)),
          IF(n%4=0, NULL, REPEAT('x', n%50))
   FROM (WITH RECURSIVE s(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM s WHERE n<1000) SELECT n FROM s) x"
q "SET timestamp = UNIX_TIMESTAMP('2026-11-16 12:00:00'); CALL partman.run_maintenance_table('t.ev', NULL, FALSE)"
eq "retention left the archive table with 1000 rows" "$(q "SELECT COUNT(*) FROM t.ev_p20261110")" 1000

# 4. the export
OUTD="$TW/out"
exp() { MYSQL_PWD="$PW" MYSQL="$TW/mysql-wrap" DUCKDB="$DUCK" bash "$SCRIPT" --host "$H" --port "$P" --user "$U" "$@" 2>&1; }
out="$(exp --table t.ev --partition p20261110 --target "$OUTD")"; rc=$?
eq "export exits 0" "$rc" 0
[[ $rc -eq 0 ]] || echo "# $out" | head -n 8
eq "the Parquet file exists" "$([[ -s "$OUTD/t.ev_p20261110.parquet" ]] && echo yes || echo no)" yes
dq() { "$DUCK" -list -noheader -c "$1" 2>&1; }
F="$OUTD/t.ev_p20261110.parquet"
eq "read back: 1000 rows" "$(dq "SELECT count(*) FROM read_parquet('$F')")" 1000
eq "read back: NULL counts survive (qty, amount, name, note)" \
  "$(dq "SELECT count(qty)||','||count(amount)||','||count(name)||','||count(note) FROM read_parquet('$F')")" "900,858,800,750"
eq "read back: accented utf8mb4 text, DECIMAL and microseconds" \
  "$(dq "SELECT name||'|'||amount||'|'||strftime(created_at, '%H:%M:%S.%f') FROM read_parquet('$F') WHERE id = 11")" \
  "café 11|13.5795|00:14:07.000011"
eq "manifest row verified" "$(q "SELECT status FROM partman.part_export WHERE archive_table = 'ev_p20261110'")" verified
eq "manifest rows_exported = rows_table = 1000" \
  "$(q "SELECT CONCAT(rows_exported, '/', rows_table) FROM partman.part_export WHERE archive_table = 'ev_p20261110'")" "1000/1000"

# 5. a table that does not exist: DuckDB fails, the script exits 1 and writes nothing
out="$(exp --table t.ev --partition p20990101 --target "$TW/out2")"; rc=$?
eq "missing archive table: exit 1" "$rc" 1
eq "missing archive table: no file written" "$(ls "$TW/out2" 2>/dev/null | wc -l | tr -d ' ')" 0

tap_finish
