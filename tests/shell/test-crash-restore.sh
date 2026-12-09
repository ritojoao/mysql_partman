#!/usr/bin/env bash
# Server crash (kill -9 of mariadbd) in the middle of restore_partition: the LOAD DATA of 400000 rows runs inside the call.
# One transaction: crash recovery rolls it back. After the restart the archive table t.<table>_<partition> is either absent or
# empty, never partial, and nothing says the restore worked: no 'ok' row of action restore in part_log. The same call
# without replace is refused while the empty table is there; with replace it restores every row (count and CRC32 sum) and
# part_log gets its 'ok' row. The export manifest, written before, is untouched.
# MySQL refuses LOAD DATA inside a routine (errno 1295): restore_partition leaves the load to the client there, so no crash can
# fall inside the call. The test is skipped on MySQL (one skip line) instead of killing a server that is idle.
# The test starts a server of its own on its own volume (tests/shell/crash-lib.sh) and removes it on exit.
# Usage: test-crash-restore.sh <container of the suite>   (PW in the environment)
SUITE_C="${1:?usage: test-crash-restore.sh <container>}"
source "$(dirname "$0")/../lib.sh"
source "$(dirname "$0")/crash-lib.sh"

tap_plan 15
if [[ "$(docker inspect -f '{{.Config.Image}}' "$SUITE_C")" != *mariadb* ]]; then
  tap_plan 1
  skip "restore_partition crash" "mysql: restore_partition cannot run LOAD DATA inside a routine (errno 1295), the load is the client's; the crash window of the call does not exist"
  tap_finish
  exit 0
fi
if ! crash_boot "$SUITE_C" restore; then fail "own server started and product installed"; tap_finish; exit 0; fi
pass "own server $(q 'SELECT VERSION()') started, product installed"

DIR=$(q "SELECT COALESCE(NULLIF(@@secure_file_priv, ''), '/tmp/')")
[[ "$DIR" == */ ]] || DIR="$DIR/"
PFX="mpmcrash_rs"
PART="p$(q "SELECT DATE_FORMAT(CURDATE() - INTERVAL 1 DAY, '%Y%m%d')")"
START_DAY="$(q "SELECT CURDATE() - INTERVAL 3 DAY")"
sumcols() { q "SELECT CONCAT(COUNT(*), '/', SUM(CRC32(CONCAT_WS('|', id, created_at, v, pad)))) FROM $1"; }
ARCH="t.ex_${PART}"
arch_exists() { q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'ex_${PART}'"; }

q "CREATE TABLE t.ex (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, pad VARCHAR(80) NOT NULL, PRIMARY KEY (id, created_at))"
q "CALL partman.create_partition('t.ex', 'created_at', '1 day', '{\"start_partition\": \"$START_DAY\", \"premake\": 2}')"
q "INSERT INTO t.ex (created_at, v, pad) SELECT CURDATE() - INTERVAL 1 DAY + INTERVAL (n % 86400) SECOND, n, CONCAT('row-', n, '-', REPEAT('x', 50)) FROM $(crash_seq 400000)"
q "UPDATE partman.part_config SET export_target = 'file://${DIR}${PFX}' WHERE table_name = 'ex'"
WANT="$(sumcols "t.ex PARTITION ($PART)")"
eq "setup: 400000 rows in the partition $PART" "${WANT%%/*}" "400000"
q "CALL partman.export_partition('t.ex', '$PART', NULL)" >/dev/null 2>&1
eq "setup: exported and verified" "$(q "SELECT status FROM partman.part_export WHERE partition_name = '$PART'")" "verified"
q "ALTER TABLE t.ex DROP PARTITION $PART"
MANIFEST="$(q "SELECT CONCAT_WS('/', status, rows_table, rows_exported, target_uri) FROM partman.part_export WHERE partition_name = '$PART'")"

# the load of 400000 rows is over in a fraction of a second: a tenth of a core for the server while it runs
docker update --cpu-period 100000 --cpu-quota 10000 "$C" >/dev/null 2>&1
q "CALL partman.restore_partition('t.ex', '$PART', '{}')" >/dev/null 2>&1 &
bg=$!
crash_sleep_until '[[ "$(q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE INFO LIKE '"'"'LOAD DATA%'"'"'" 2>/dev/null)" -ge 1 ]]' 600
seen=$?
crash_kill
wait "$bg" 2>/dev/null
eq "the LOAD DATA was running when the server was killed" "$seen" "0"
docker update --cpu-quota -1 "$C" >/dev/null 2>&1
crash_restart
eq "the server is up again" "$(q "SELECT 1")" "1"

if [[ "$(arch_exists)" == 1 ]]; then
  rows="$(q "SELECT COUNT(*) FROM $ARCH")"
  echo "# state after the crash: the archive table exists with $rows rows (the load was rolled back)"
  eq "the archive table is empty, never partial" "$rows" "0"
else
  echo "# state after the crash: no archive table"
  pass "the archive table is absent, never partial"
fi
eq "nothing says the restore worked: no ok row of action restore in part_log" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'restore' AND status = 'ok'")" "0"
eq "the export manifest is as it was" "$(q "SELECT CONCAT_WS('/', status, rows_table, rows_exported, target_uri) FROM partman.part_export WHERE partition_name = '$PART'")" "$MANIFEST"
eq "the maintenance lock is free" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "1"
if [[ "$(arch_exists)" == 1 ]]; then
  out=$(q "CALL partman.restore_partition('t.ex', '$PART', '{}')" 2>&1)
  eq "the same call without replace is refused while the table is there" "$(grep -c "already exists: pass replace" <<< "$out" | tr -d ' ')" "1"
else
  pass "no table: the refusal case does not apply"
fi
out=$(q "CALL partman.restore_partition('t.ex', '$PART', '{\"replace\": true}')" 2>&1)
eq "restore with replace runs without an error" "$(grep -c '^ERROR' <<< "$out" | tr -d ' ')" "0"
eq "the archive table has every row (count and checksum)" "$(sumcols "$ARCH")" "$WANT"
eq "part_log has the ok row of the restore" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'restore' AND status = 'ok'")" "1"
eq "no table left over from the replace" "$(q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME LIKE 'ex\\_p%'")" "1"
out=$(q "CALL partman.run_maintenance()" 2>&1)
eq "run_maintenance runs clean afterwards" "$(grep -c '^ERROR' <<< "$out" | tr -d ' ')" "0"

tap_finish
