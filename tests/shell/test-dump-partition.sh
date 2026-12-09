#!/usr/bin/env bash
# bin/dump_partition.sh on archive tables that retention leaves behind: dump, checksum, verify, drop only
# after verification; a dry run changes nothing; a damaged dump, a tampered row count, a truncated dump
# and a table that changed since the dump are all detected and keep the table.
# The script runs inside the container (it needs the mysql and mysqldump clients, gzip, sha256sum; MariaDB images name
# the dump tool mariadb-dump, the harness sets MYSQLDUMP for them);
# with run-local.sh it runs on this machine against $MPM_HOST.
# Usage: test-dump-partition.sh <container>   (PW in the environment)
C="${1:?usage: test-dump-partition.sh <container>}"
source "$(dirname "$0")/../lib.sh"
ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"

if [[ -n "${MPM_HOST:-}" ]]; then
  DIR="$(mktemp -d)"
  cx() { bash -c "$1"; }
  dp() { MYSQL_PWD="$PW" MYSQL="${MPM_CLIENT:-mysql}" MYSQLDUMP="${MYSQLDUMP:-mysqldump}" bash "$ROOT/bin/dump_partition.sh" --host "$MPM_HOST" --port "${MPM_PORT:-3306}" --user "${MPM_USER:-root}" "$@"; }
  dp_nopw() { MYSQL="${MPM_CLIENT:-mysql}" MYSQLDUMP="${MYSQLDUMP:-mysqldump}" bash "$ROOT/bin/dump_partition.sh" "$@"; }
  CLIENT_HOST_LINES="host=$MPM_HOST
port=${MPM_PORT:-3306}"
else
  DIR=/tmp/mpm-dump-test
  cx() { docker exec -i "$C" bash -c "$1"; }
  docker exec "$C" mkdir -p "$DIR" && docker cp "$ROOT/bin/dump_partition.sh" "$C:$DIR/dump_partition.sh"
  dp() { docker exec -i -e MYSQL_PWD="$PW" -e MYSQL="${MPM_CLIENT:-mysql}" -e MYSQLDUMP="${MYSQLDUMP:-mysqldump}" "$C" bash "$DIR/dump_partition.sh" --user root "$@"; }
  dp_nopw() { docker exec -i -e MYSQL="${MPM_CLIENT:-mysql}" -e MYSQLDUMP="${MYSQLDUMP:-mysqldump}" "$C" bash "$DIR/dump_partition.sh" "$@"; }
  CLIENT_HOST_LINES=""
fi
cleanup() {
  cx "rm -rf '$DIR/out' '$DIR/client.cnf' '$DIR/dump_partition.sh'; rmdir '$DIR' 2>/dev/null" >/dev/null 2>&1
  q "DROP DATABASE IF EXISTS t_restore" >/dev/null 2>&1
}
trap cleanup EXIT
OUT="$DIR/out"

tap_plan 38

# --- archive tables made by retention, as in real life -------------------------------------------
q "CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, payload VARCHAR(80),
     PRIMARY KEY (id, created_at))"
q "SET timestamp = UNIX_TIMESTAMP('2026-11-10 12:00:00');
   CALL partman.create_partition('t.ev', 'created_at', '1 day', '{\"premake\": 3, \"retention\": \"2 day\", \"retention_keep_table\": true}')"
q "INSERT INTO t.ev (created_at, payload) VALUES
     ('2026-11-10 08:00:00', 'line1\nline2 ''quoted'' \\\\ backslash'),
     ('2026-11-10 09:00:00', CONCAT('caf', CONVERT(UNHEX('C3A9') USING utf8mb4), ' ', CONVERT(UNHEX('E29883') USING utf8mb4))),
     ('2026-11-10 10:00:00', NULL),
     ('2026-11-11 08:00:00', 'b1'),
     ('2026-11-12 08:00:00', 'c1'), ('2026-11-12 09:00:00', 'c2')"
q "SET timestamp = UNIX_TIMESTAMP('2026-11-16 12:00:00'); CALL partman.run_maintenance_table('t.ev', NULL, FALSE)"
eq "retention left four archive tables" \
  "$(q "SELECT GROUP_CONCAT(TABLE_NAME ORDER BY TABLE_NAME) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME LIKE 'ev\\_p%'")" \
  "ev_p20261110,ev_p20261111,ev_p20261112,ev_p20261113"
rows() { q "SELECT COUNT(*) FROM t.$1" 2>&1; }
gone() { q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = '$1'"; }
fp() { q "SELECT SHA2(GROUP_CONCAT(CONCAT_WS('|', id, created_at, IFNULL(payload, '<null>')) ORDER BY id), 256) FROM $1"; }

# --- refusals ------------------------------------------------------------------------------------
out=$(dp --output-dir "$OUT" t.ev 2>&1); rc=$?
[[ $rc -eq 1 && "$out" == *"partition definition"* ]] && pass "refuses a partitioned table" || fail "refuses a partitioned table" "rc=$rc $out"
out=$(dp --output-dir "$OUT" t.no_such_table 2>&1); rc=$?
[[ $rc -eq 1 && "$out" == *"table not found"* ]] && pass "refuses a table that does not exist" || fail "refuses a table that does not exist" "rc=$rc $out"
out=$(dp --output-dir "$OUT" 'bad`name.x' 2>&1); rc=$?
[[ $rc -eq 1 && "$out" == *"not a usable"* ]] && pass "refuses a name with a backtick" || fail "refuses a name with a backtick" "rc=$rc $out"
out=$(dp --password=secret --output-dir "$OUT" t.ev_p20261110 2>&1); rc=$?
[[ $rc -eq 2 && "$out" == *"password on the command line"* ]] && pass "refuses a password on the command line" || fail "refuses a password on the command line" "rc=$rc $out"
out=$(dp --output-dir "$OUT" 2>&1); rc=$?
rcs="$rc"
for bad in --drop=0 --drop=false --dry-run=1; do
  out=$(dp "$bad" --output-dir "$OUT" t.ev_p20261110 2>&1); rc=$?
  [[ "$out" == *"${bad%%=*} takes no value"* ]] || rc="no message: $out"
  rcs="$rcs $rc"
done
eq "usage errors: no table given, a flag given a value (--drop=0, --drop=false, --dry-run=1)" "$rcs" "2 2 2 2"
out=$(dp --output-dir "$OUT" --user no_such_user_x t.ev_p20261110 2>&1); rc=$?
[[ $rc -eq 1 ]] && pass "a connection that fails stops before any file" || fail "a connection that fails stops before any file" "rc=$rc $out"
eq "nothing written by the refusals" "$(cx "ls '$OUT' 2>/dev/null | wc -l" | tr -d ' ')" "0"
eq "tables untouched by the refusals" "$(rows ev_p20261110)" "3"

# --- dry run -------------------------------------------------------------------------------------
out=$(dp --dry-run --drop --output-dir "$OUT" t.ev_p20261110 2>&1); rc=$?
[[ $rc -eq 0 && "$out" == *"would write"* && "$out" == *"would then drop t.ev_p20261110"* ]] \
  && pass "dry run prints the plan" || fail "dry run prints the plan" "rc=$rc $out"
eq "dry run: no output directory, no files" "$(cx "[ -e '$OUT' ] && echo exists || echo none")" "none"
eq "dry run: the table is still there with its rows" "$(rows ev_p20261110)" "3"

# --- dump and verify, table kept ----------------------------------------------------------------
out=$(dp --output-dir "$OUT" t.ev_p20261110 2>&1); rc=$?
[[ $rc -eq 0 && "$out" == *"verified: checksum ok, 3 row(s)"* && "$out" == *"table kept"* ]] \
  && pass "dump and verify, without --drop" || fail "dump and verify, without --drop" "rc=$rc $out"
A="$(cx "ls '$OUT' | grep -E '^t\\.ev_p20261110\\..*\\.sql\\.gz\$'" | head -n 1)"
eq "files: dump, checksum, metadata" "$(cx "ls '$OUT' | grep -c \"^$A\"" | tr -d ' ')" "3"
eq "the checksum file verifies with sha256sum" "$(cx "cd '$OUT' && sha256sum -c --quiet '$A.sha256' && echo ok")" "ok"
eq "the metadata records the table and the row count" "$(cx "grep -E '^(table|rows)=' '$OUT/$A.meta' | tr '\n' ' '")" "table=t.ev_p20261110 rows=3 "
eq "the dump holds one INSERT per row" "$(cx "gzip -dc '$OUT/$A' | grep -c '^INSERT INTO '" | tr -d ' ')" "3"
eq "without --drop the table is kept" "$(rows ev_p20261110)" "3"
q "CREATE DATABASE t_restore"
if [[ -n "${MPM_HOST:-}" ]]; then
  cx "gzip -dc '$OUT/$A'" | mysql_client t_restore
else
  docker exec -i -e MYSQL_PWD="$PW" "$C" bash -c "gzip -dc '$OUT/$A' | ${MPM_CLIENT:-mysql} -uroot t_restore"
fi
eq "the dump restores to identical rows (newline, quotes, backslash, UTF-8, NULL)" "$(fp t_restore.ev_p20261110)" "$(fp t.ev_p20261110)"
q "DROP DATABASE t_restore"

# --- a damaged dump keeps the table -------------------------------------------------------------
cx "cp '$OUT/$A' '$OUT/damaged.gz'; sed 's/  .*/  damaged.gz/' '$OUT/$A.sha256' > '$OUT/damaged.gz.sha256'; cp '$OUT/$A.meta' '$OUT/damaged.gz.meta'
    printf 'X' | dd of='$OUT/damaged.gz' bs=1 seek=30 conv=notrunc 2>/dev/null"
out=$(dp --verify "$OUT/damaged.gz" --drop 2>&1); rc=$?
[[ $rc -eq 1 && "$out" == *"CHECKSUM MISMATCH"* ]] && pass "a damaged dump is detected by the checksum" || fail "a damaged dump is detected by the checksum" "rc=$rc $out"
eq "damaged dump: the table is kept" "$(rows ev_p20261110)" "3"

# a damaged dump whose checksum file was regenerated: the content checks still catch it
cx "cd '$OUT' && gzip -dc '$A' | head -c 600 > trunc.sql && sha256sum trunc.sql > trunc.sql.sha256 && cp '$A.meta' trunc.sql.meta"
out=$(dp --verify "$OUT/trunc.sql" --drop 2>&1); rc=$?
[[ $rc -eq 1 && "$out" == *"truncated"* ]] && pass "a truncated dump with a fresh checksum is detected" || fail "a truncated dump with a fresh checksum is detected" "rc=$rc $out"
eq "truncated dump: the table is kept" "$(rows ev_p20261110)" "3"

cx "cd '$OUT' && gzip -dc '$A' | grep -v '^INSERT INTO .*NULL' > cut.sql && sha256sum cut.sql > cut.sql.sha256 && cp '$A.meta' cut.sql.meta"
out=$(dp --verify "$OUT/cut.sql" --drop 2>&1); rc=$?
[[ $rc -eq 1 && "$out" == *"ROW COUNT MISMATCH"* && "$out" == *"holds 2 row(s)"* ]] \
  && pass "a dump with a row missing is detected by the row count" || fail "a dump with a row missing is detected by the row count" "rc=$rc $out"
eq "dump with a missing row: the table is kept" "$(rows ev_p20261110)" "3"

cx "cp '$OUT/$A' '$OUT/meta.gz'; cp '$OUT/$A.sha256' '$OUT/meta.gz.sha256'; sed 's/^rows=3/rows=4/' '$OUT/$A.meta' > '$OUT/meta.gz.meta'"
cx "cd '$OUT' && sed -i 's/$A/meta.gz/' meta.gz.sha256"
out=$(dp --verify "$OUT/meta.gz" --drop 2>&1); rc=$?
[[ $rc -eq 1 && "$out" == *"ROW COUNT MISMATCH"* ]] && pass "a tampered row count is detected" || fail "a tampered row count is detected" "rc=$rc $out"
eq "tampered row count: the table is kept" "$(rows ev_p20261110)" "3"

out=$(dp --verify "$OUT/$A.sha256" --drop 2>&1); rc=$?
[[ $rc -eq 1 ]] && pass "a file with no metadata beside it is refused" || fail "a file with no metadata beside it is refused" "rc=$rc $out"

# the table changed after the dump
q "INSERT INTO t.ev_p20261110 (created_at, payload) VALUES ('2026-11-10 11:00:00', 'late')"
out=$(dp --verify "$OUT/$A" --drop 2>&1); rc=$?
[[ $rc -eq 1 && "$out" == *"the table changed"* ]] && pass "a table that changed since the dump is not dropped" || fail "a table that changed since the dump is not dropped" "rc=$rc $out"
eq "changed table: kept, with the late row" "$(rows ev_p20261110)" "4"
q "DELETE FROM t.ev_p20261110 WHERE payload = 'late'"

# --- verify later, then drop ---------------------------------------------------------------------
out=$(dp --verify "$OUT/$A" --drop --dry-run 2>&1); rc=$?
[[ $rc -eq 0 && "$out" == *"would drop"* && "$(rows ev_p20261110)" == "3" ]] && pass "--verify --drop --dry-run verifies and drops nothing" || fail "--verify --drop --dry-run verifies and drops nothing" "rc=$rc $out"
out=$(dp --verify "$OUT/$A" --drop 2>&1); rc=$?
[[ $rc -eq 0 && "$out" == *"dropped t.ev_p20261110"* && "$(gone ev_p20261110)" == "0" ]] \
  && pass "--verify --drop drops after a good verification" || fail "--verify --drop drops after a good verification" "rc=$rc $out"

# --- dump, verify and drop in one run, uncompressed ----------------------------------------------
out=$(dp --output-dir "$OUT" --compress none --drop t.ev_p20261111 2>&1); rc=$?
[[ $rc -eq 0 && "$out" == *"verified: checksum ok, 1 row(s)"* && "$out" == *"dropped t.ev_p20261111"* ]] \
  && pass "dump, verify and drop in one run" || fail "dump, verify and drop in one run" "rc=$rc $out"
eq "the table is gone" "$(gone ev_p20261111)" "0"
B="$(cx "ls '$OUT' | grep -E '^t\\.ev_p20261111\\..*\\.sql\$'" | head -n 1)"
eq "plain dump, checksum and metadata are kept" "$(cx "ls '$OUT' | grep -c \"^$B\"" | tr -d ' ')" "3"
eq "the plain dump has the row" "$(cx "grep -c '^INSERT INTO ' '$OUT/$B'" | tr -d ' ')" "1"

# --- an empty archive table, and credentials from an option file ---------------------------------
cx "printf '[client]\nuser=root\npassword=%s\n%s\n' '$PW' '$CLIENT_HOST_LINES' > '$DIR/client.cnf'; chmod 600 '$DIR/client.cnf'"
out=$(dp_nopw --defaults-file "$DIR/client.cnf" --output-dir "$OUT" --drop t.ev_p20261113 2>&1); rc=$?
[[ $rc -eq 0 && "$out" == *"0 row(s)"* && "$(gone ev_p20261113)" == "0" ]] \
  && pass "an empty table, credentials from --defaults-file" || fail "an empty table, credentials from --defaults-file" "rc=$rc $out"

# --- a table that partman manages is refused -----------------------------------------------------
q "CREATE TABLE t.plain_managed (id INT NOT NULL PRIMARY KEY)"
q "INSERT INTO partman.part_config (table_schema, table_name, control_column, control_type, partition_type, partition_interval)
   VALUES ('t', 'plain_managed', 'id', 'int', 'id', '10')" >/dev/null 2>&1
managed=$(q "SELECT COUNT(*) FROM partman.part_config WHERE table_name = 'plain_managed'")
if [[ "$managed" == "1" ]]; then
  out=$(dp --output-dir "$OUT" t.plain_managed 2>&1); rc=$?
  [[ $rc -eq 1 && "$out" == *"managed by partman"* ]] && pass "refuses a table in partman.part_config" || fail "refuses a table in partman.part_config" "rc=$rc $out"
else
  pass "# SKIP could not register a managed table (part_config layout)"
fi
tap_finish
