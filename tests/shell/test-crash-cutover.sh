#!/usr/bin/env bash
# Server crash (kill -9 of mysqld/mariadbd) during convert_cutover, at two points.
# A: the atomic RENAME is waiting for a metadata lock (a transaction left open on the table) when the server dies: after
#    the restart all or nothing: the plain table keeps its name and its rows, the new one is as it was, no <t>_old, part_config
#    unchanged; the same call then succeeds and the names are swapped, every row in place (count and CRC32 sum).
# B: the server dies after the RENAME, while the tail is being copied (part_config names the live table already). The
#    names are swapped (the RENAME is one atomic statement), <t>_old holds every row, the call is not done; the documented
#    recovery (option rollback) swaps back with every row, and the forward call then ends the conversion.
# The test starts a server of its own on its own volume (tests/shell/crash-lib.sh) and removes it on exit.
# Usage: test-crash-cutover.sh <container of the suite>   (PW in the environment)
SUITE_C="${1:?usage: test-crash-cutover.sh <container>}"
source "$(dirname "$0")/../lib.sh"
source "$(dirname "$0")/crash-lib.sh"

tap_plan 36
if ! crash_boot "$SUITE_C" cutover; then fail "own server started and product installed"; tap_finish; exit 0; fi
pass "own server $(q 'SELECT VERSION()') started, product installed"
START_DAY="$(q "SELECT CURDATE() - INTERVAL 5 DAY")"
partitioned() { q "SELECT COUNT(*) > 0 FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = '$1' AND PARTITION_NAME IS NOT NULL"; }
exists() { q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = '$1'"; }
# mk NAME ROWS: plain table NAME with ROWS rows and NAME_new, partitioned, filled by partition_data_proc
mk() {
  q "CREATE TABLE t.$1 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id))"
  q "INSERT INTO t.$1 (created_at, v) SELECT NOW() - INTERVAL n MINUTE, n FROM $(crash_seq "$2")"
  q "CREATE TABLE t.$1_new LIKE t.$1"
  q "ALTER TABLE t.$1_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at)"
  q "CALL partman.create_partition('t.$1_new', 'created_at', '1 day', '{\"start_partition\": \"$START_DAY\", \"premake\": 2}')"
  q "CALL partman.partition_data_proc('t.$1_new', 't.$1', '{\"batch_size\": 1000}')"
}
nproc_like() { q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE INFO LIKE '$1'" 2>/dev/null; }
errs() { grep -c '^ERROR' <<< "$1" | tr -d ' '; }

# ---- A: killed while the RENAME waits for the lock ---------------------------------------------------------------------
mk lw 2000
WANT_A="$(crash_sum t.lw)"
eq "A setup: 2000 rows in the plain table and in the new one" "$(crash_sum t.lw_new)" "$WANT_A"
q "START TRANSACTION; SELECT COUNT(*) FROM t.lw; SELECT SLEEP(100); COMMIT" >/dev/null 2>&1 &
holder=$!
crash_sleep_until '[[ "$(nproc_like "SELECT SLEEP(100)%")" -ge 1 ]]' 100
q "CALL partman.convert_cutover('t.lw', 't.lw_new', '{\"lock_wait_timeout\": 60}')" >/dev/null 2>&1 &
bg=$!
crash_sleep_until '[[ "$(nproc_like "RENAME TABLE%")" -ge 1 ]]' 300
seen=$?
crash_kill
wait "$bg" "$holder" 2>/dev/null
eq "A: the RENAME was waiting when the server was killed" "$seen" "0"
crash_restart
eq "A: the server is up again" "$(q "SELECT 1")" "1"
eq "A: lw is still the plain table" "$(partitioned lw)" "0"
eq "A: lw_new is still the partitioned one" "$(partitioned lw_new)" "1"
eq "A: no lw_old" "$(exists lw_old)" "0"
eq "A: lw has every row (count and checksum)" "$(crash_sum t.lw)" "$WANT_A"
eq "A: lw_new has every row (count and checksum)" "$(crash_sum t.lw_new)" "$WANT_A"
eq "A: part_config still names lw_new" "$(q "SELECT table_name FROM partman.part_config")" "lw_new"
eq "A: the locks are free" "$(q "SELECT CONCAT(IS_FREE_LOCK('partman.maintenance'), IS_FREE_LOCK(CONCAT('partman_data_', (SELECT id FROM partman.part_config LIMIT 1))))")" "11"
out=$(q "CALL partman.convert_cutover('t.lw', 't.lw_new', '{\"lock_wait_timeout\": 5}')" 2>&1)
eq "A: the same call succeeds" "$(errs "$out")" "0"
eq "A: lw is the partitioned table" "$(partitioned lw)" "1"
eq "A: lw_old is the plain one" "$(partitioned lw_old)" "0"
eq "A: part_config names lw" "$(q "SELECT table_name FROM partman.part_config")" "lw"
eq "A: every row in the new lw (count and checksum)" "$(crash_sum t.lw)" "$WANT_A"
eq "A: the daily partitions follow each other" "$(crash_contiguous t lw)" "1"
out=$(q "CALL partman.run_maintenance()" 2>&1)
eq "A: run_maintenance afterwards runs clean" "$(errs "$out")/$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error'")" "0/0"

# ---- B: killed after the RENAME, during the tail copy ------------------------------------------------------------------
mk cb 3000
q "INSERT INTO t.cb (created_at, v) SELECT NOW() + INTERVAL n SECOND, 100000 + n FROM $(crash_seq 80000)"
WANT_B="$(crash_sum t.cb)"
eq "B setup: 83000 rows in the plain table, 3000 in the new one" "${WANT_B%%/*}/$(q "SELECT COUNT(*) FROM t.cb_new")" "83000/3000"
q "CALL partman.convert_cutover('t.cb', 't.cb_new', '{\"batch_size\": 500}')" >/dev/null 2>&1 &
bg=$!
crash_sleep_until '[[ "$(exists cb_old 2>/dev/null)" == 1 ]]' 600
seen=$?
crash_kill
wait "$bg" 2>/dev/null
eq "B: the swap had happened when the server was killed" "$seen" "0"
crash_restart
eq "B: the server is up again" "$(q "SELECT 1")" "1"
eq "B: the swap is whole: cb is the partitioned table, cb_old the plain one" "$(partitioned cb)/$(partitioned cb_old)/$(exists cb_new)" "1/0/0"
eq "B: cb_old holds every row (count and checksum)" "$(crash_sum t.cb_old)" "$WANT_B"
eq "B: part_config names the live table" "$(q "SELECT table_name FROM partman.part_config WHERE table_name LIKE 'cb%'")" "cb"
eq "B: the call did not finish: no 'done' row in part_log" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'convert_cutover' AND message LIKE 'done: t.cb %'")" "0"
tail_rows="$(q "SELECT COUNT(*) FROM t.cb")"
echo "# rows of the tail already in the partitioned table when the server died: $((tail_rows - 3000)) of 80000"
eq "B: the partitioned table has no row the old one lacks" "$(q "SELECT COUNT(*) FROM t.cb c LEFT JOIN t.cb_old o ON o.id = c.id WHERE o.id IS NULL")" "0"
out=$(q "CALL partman.convert_cutover('t.cb', 't.cb_new', NULL)" 2>&1)
eq "B: the same call again says that the conversion did not finish" "$(grep -c "that call did not finish" <<<"$out")" "1"
out=$(q "CALL partman.convert_cutover('t.cb', 't.cb_new', '{\"rollback\": true}')" 2>&1)
eq "B: the documented recovery (rollback) runs without an error" "$(errs "$out")" "0"
eq "B: after the rollback cb is the plain table again, with every row" "$(partitioned cb)/$(crash_sum t.cb)" "0/$WANT_B"
eq "B: after the rollback part_config names cb_new" "$(q "SELECT table_name FROM partman.part_config WHERE table_name LIKE 'cb%'")" "cb_new"
out=$(q "CALL partman.convert_cutover('t.cb', 't.cb_new', '{\"batch_size\": 5000}')" 2>&1)
eq "B: the forward call then succeeds" "$(errs "$out")" "0"
eq "B: cb is the partitioned table with every row (count and checksum)" "$(partitioned cb)/$(crash_sum t.cb)" "1/$WANT_B"
eq "B: part_config names cb" "$(q "SELECT table_name FROM partman.part_config WHERE table_name LIKE 'cb%'")" "cb"
eq "B: the old table is there for the DBA to drop" "$(exists cb_old)" "1"
out=$(q "CALL partman.run_maintenance()" 2>&1)
eq "B: run_maintenance afterwards runs clean" "$(errs "$out")" "0"
eq "B: the daily partitions follow each other" "$(crash_contiguous t cb)" "1"

tap_finish
