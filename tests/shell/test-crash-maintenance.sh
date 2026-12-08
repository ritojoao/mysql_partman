#!/usr/bin/env bash
# Server crash (kill -9 of mysqld/mariadbd) in the middle of run_maintenance: the premake REORGANIZE of a pmax with 80000 rows
# and the retention that exchanges old partitions into t_archive. The kill comes while a partition ALTER runs.
# Whatever step the server was in, after the restart: no row is lost or twice (count and CRC32 sum over the table and
# its archive tables), the table answers, the same run_maintenance converges (premake reached, expired partitions
# archived, daily partitions follow each other, nothing in pmax), a second run changes nothing, and part_log has no error row
# from the runs after the crash. MariaDB has no atomic partition DDL guarantee that this test can rely on: if the layout
# after the crash is a documented half-state (the ALTER done, the rest not), the test prints which one it saw.
# The test starts a server of its own on its own volume (tests/shell/crash-lib.sh) and removes it on exit.
# Usage: test-crash-maintenance.sh <container of the suite>   (PW in the environment)
SUITE_C="${1:?usage: test-crash-maintenance.sh <container>}"
source "$(dirname "$0")/../lib.sh"
source "$(dirname "$0")/crash-lib.sh"

tap_plan 29
if ! crash_boot "$SUITE_C" maint; then fail "own server started and product installed"; 
# ---- round 2: the retention step stopped by a metadata lock, the server killed while the EXCHANGE waits --------------------
# Before the EXCHANGE the run has created the archive table (CREATE TABLE ... LIKE, REMOVE PARTITIONING): the crash leaves
# an empty archive table next to a table that still holds the partition. The next run reuses it.
q "CREATE TABLE t.m2 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id, created_at))"
q "CALL partman.create_partition('t.m2', 'created_at', '1 day', '{\"start_partition\": \"$START_DAY\", \"premake\": 2}')"
q "INSERT INTO t.m2 (created_at, v) SELECT CURDATE() - INTERVAL (n % 10) DAY + INTERVAL n SECOND, n FROM $(crash_seq 3000)"
q "UPDATE partman.part_config SET premake = 2, retention = '5 days', retention_keep_table = 1, retention_schema = 't_archive' WHERE table_name = 'm2'"
WANT2="$(crash_sum t.m2)"
eq "round 2 setup: 3000 rows" "${WANT2%%/*}" "3000"
LOGMARK="$(q "SELECT COALESCE(MAX(id), 0) FROM partman.part_log")"
q "START TRANSACTION; SELECT COUNT(*) FROM t.m2; SELECT SLEEP(100); COMMIT" >/dev/null 2>&1 &
holder=$!
crash_sleep_until '[[ "$(q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE INFO LIKE '"'"'SELECT SLEEP(100)%'"'"'" 2>/dev/null)" -ge 1 ]]' 100
q "CALL partman.run_maintenance()" >/dev/null 2>&1 &
bg=$!
crash_sleep_until '[[ "$(q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE INFO LIKE '"'"'ALTER TABLE%EXCHANGE PARTITION%'"'"'" 2>/dev/null)" -ge 1 ]]' 200
seen=$?
echo "# archive tables of m2 when the server is killed: $(q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't_archive' AND TABLE_NAME LIKE 'm2\_p%'")"
crash_kill
wait "$bg" "$holder" 2>/dev/null
eq "round 2: the EXCHANGE was waiting on the lock when the server was killed" "$seen" "0"
crash_restart
eq "round 2: the server is up again" "$(q "SELECT 1")" "1"
echo "# state after the crash: $(q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't_archive' AND TABLE_NAME LIKE 'm2\_p%'") archive table(s) of m2, the partitions of m2: $(parts t m2 | cut -c1-60)..."
eq "round 2 after the crash: no row lost or twice (table plus archive tables)" "$(sum_all m2)" "$WANT2"
out=$(q "CALL partman.run_maintenance()" 2>&1)
eq "round 2: the next run_maintenance runs without an error" "$(grep -c '^ERROR' <<< "$out" | tr -d ' ')" "0"
eq "round 2 converged: no row lost or twice" "$(sum_all m2)" "$WANT2"
eq "round 2 converged: the daily partitions follow each other" "$(crash_contiguous t m2)" "1"
eq "round 2 converged: none older than 5 days left in the table" "$(q "SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'm2' AND PARTITION_NAME REGEXP '^p[0-9]{8}\$' AND PARTITION_NAME < CONCAT('p', DATE_FORMAT(CURDATE() - INTERVAL 5 DAY, '%Y%m%d'))")" "0"
LAYOUT="$(parts t m2)"; ARCH="$(archives m2)"
out=$(q "CALL partman.run_maintenance()" 2>&1)
eq "round 2: a further run is clean and changes nothing" "$(grep -c '^ERROR' <<< "$out" | tr -d ' ')/$([[ "$(parts t m2)" == "$LAYOUT" && "$(archives m2)" == "$ARCH" ]] && echo same)" "0/same"
eq "round 2: part_log has no error row since the crash" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error' AND id > $LOGMARK")" "0"

tap_finish; exit 0; fi
pass "own server $(q 'SELECT VERSION()') started, product installed"

START_DAY="$(q "SELECT CURDATE() - INTERVAL 10 DAY")"
q "CREATE TABLE t.mt (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id, created_at), KEY ix_v (v))"
q "CALL partman.create_partition('t.mt', 'created_at', '1 day', '{\"start_partition\": \"$START_DAY\", \"premake\": 2}')"
# 3000 rows in the past days (they live in daily partitions) and 80000 rows beyond the last partition (in pmax)
q "INSERT INTO t.mt (created_at, v) SELECT CURDATE() - INTERVAL (n % 10) DAY + INTERVAL n SECOND, n FROM $(crash_seq 3000)"
q "INSERT INTO t.mt (created_at, v) SELECT CURDATE() + INTERVAL (4 + n % 5) DAY + INTERVAL n % 80000 SECOND, n FROM $(crash_seq 80000)"
q "UPDATE partman.part_config SET premake = 8, retention = '5 days', retention_keep_table = 1, retention_schema = 't_archive' WHERE table_name = 'mt'"
WANT="$(crash_sum t.mt)"
eq "setup: 83000 rows" "${WANT%%/*}" "83000"
eq "setup: 80000 of them in pmax" "$(q "SELECT COUNT(*) FROM t.mt PARTITION (pmax)")" "80000"
BEFORE_PARTS="$(parts t mt)"

# A reader that keeps a transaction open on t.mt holds a metadata lock, so the first ALTER of the run stays in the process
# list until the server is killed. Without it the ALTER takes about 100 ms (the other ones a few ms) and a poll that costs a
# docker exec only sometimes lands inside that window, so the test failed now and then on a slow or busy host.
q "START TRANSACTION; SELECT COUNT(*) FROM t.mt; SELECT SLEEP(100); COMMIT" >/dev/null 2>&1 &
holder=$!
crash_sleep_until '[[ "$(q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE INFO LIKE '"'"'SELECT SLEEP(100)%'"'"'" 2>/dev/null)" -ge 1 ]]' 100
q "CALL partman.run_maintenance()" >/dev/null 2>&1 &
bg=$!
crash_sleep_until '[[ "$(q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE INFO LIKE '"'"'ALTER TABLE%'"'"'" 2>/dev/null)" -ge 1 ]]' 600
seen=$?
crash_kill
wait "$bg" "$holder" 2>/dev/null
eq "an ALTER was running when the server was killed" "$seen" "0"
crash_restart
eq "the server is up again" "$(q "SELECT 1")" "1"

archives() { q "SELECT GROUP_CONCAT(CONCAT('t_archive.', TABLE_NAME) SEPARATOR ' ') FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't_archive' AND TABLE_NAME LIKE '$1\_p%'"; }
sum_all() { local a; a="$(archives "$1")"; if [[ -n "$a" && "$a" != NULL ]]; then crash_sum "t.$1" $a; else crash_sum "t.$1"; fi; }
AFTER_PARTS="$(parts t mt)"
if [[ "$AFTER_PARTS" == "$BEFORE_PARTS" ]]; then echo "# state after the crash: the layout is as before the run (nothing was applied, or the DDL was rolled back)"
else echo "# state after the crash: the layout changed before the kill (steps already applied survive; the run is not repeated by the server)"; fi
echo "# archive tables after the crash: $(q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't_archive' AND TABLE_NAME LIKE 'mt\_p%'")"
eq "after the crash: the table answers" "$(q "SELECT COUNT(*) > 0 FROM t.mt")" "1"
eq "after the crash: no row lost or twice (table plus archive tables)" "$(sum_all mt)" "$WANT"
eq "after the crash: part_config still holds the table" "$(q "SELECT COUNT(*) FROM partman.part_config WHERE table_name = 'mt'")" "1"
eq "after the crash: the maintenance lock is free" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "1"

out=$(q "CALL partman.run_maintenance()" 2>&1)
eq "the same run_maintenance runs without an error" "$(grep -c '^ERROR' <<< "$out" | tr -d ' ')" "0"
eq "converged: no row lost or twice (table plus archive tables)" "$(sum_all mt)" "$WANT"
eq "converged: the daily partitions follow each other" "$(crash_contiguous t mt)" "1"
eq "converged: premake reached (today + 8 days exists)" "$(q "SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'mt' AND PARTITION_NAME = CONCAT('p', DATE_FORMAT(CURDATE() + INTERVAL 8 DAY, '%Y%m%d'))")" "1"
eq "converged: nothing left in pmax" "$(q "SELECT COUNT(*) FROM t.mt PARTITION (pmax)")" "0"
eq "converged: the partitions past retention are archived (none older than 5 days in the table)" "$(q "SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'mt' AND PARTITION_NAME REGEXP '^p[0-9]{8}\$' AND PARTITION_NAME < CONCAT('p', DATE_FORMAT(CURDATE() - INTERVAL 5 DAY, '%Y%m%d'))")" "0"
eq "converged: the archive tables are not partitioned" "$(q "SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't_archive' AND PARTITION_NAME IS NOT NULL")" "0"
LAYOUT="$(parts t mt)"
ARCH="$(archives mt)"
out=$(q "CALL partman.run_maintenance()" 2>&1)
eq "a second run is clean and changes nothing" "$(grep -c '^ERROR' <<< "$out" | tr -d ' ')/$([[ "$(parts t mt)" == "$LAYOUT" && "$(archives mt)" == "$ARCH" ]] && echo same)" "0/same"
eq "part_log has no error row" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error'")" "0"
eq "final: count and checksum still equal" "$(sum_all mt)" "$WANT"


# ---- round 2: the retention step stopped by a metadata lock, the server killed while the EXCHANGE waits --------------------
# Before the EXCHANGE the run has created the archive table (CREATE TABLE ... LIKE, REMOVE PARTITIONING): the crash leaves
# an empty archive table next to a table that still holds the partition. The next run reuses it.
q "CREATE TABLE t.m2 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id, created_at))"
q "CALL partman.create_partition('t.m2', 'created_at', '1 day', '{\"start_partition\": \"$START_DAY\", \"premake\": 2}')"
q "INSERT INTO t.m2 (created_at, v) SELECT CURDATE() - INTERVAL (n % 10) DAY + INTERVAL n SECOND, n FROM $(crash_seq 3000)"
q "UPDATE partman.part_config SET premake = 2, retention = '5 days', retention_keep_table = 1, retention_schema = 't_archive' WHERE table_name = 'm2'"
WANT2="$(crash_sum t.m2)"
eq "round 2 setup: 3000 rows" "${WANT2%%/*}" "3000"
LOGMARK="$(q "SELECT COALESCE(MAX(id), 0) FROM partman.part_log")"
q "START TRANSACTION; SELECT COUNT(*) FROM t.m2; SELECT SLEEP(100); COMMIT" >/dev/null 2>&1 &
holder=$!
crash_sleep_until '[[ "$(q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE INFO LIKE '"'"'SELECT SLEEP(100)%'"'"'" 2>/dev/null)" -ge 1 ]]' 100
q "CALL partman.run_maintenance()" >/dev/null 2>&1 &
bg=$!
crash_sleep_until '[[ "$(q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE INFO LIKE '"'"'ALTER TABLE%EXCHANGE PARTITION%'"'"'" 2>/dev/null)" -ge 1 ]]' 200
seen=$?
echo "# archive tables of m2 when the server is killed: $(q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't_archive' AND TABLE_NAME LIKE 'm2\_p%'")"
crash_kill
wait "$bg" "$holder" 2>/dev/null
eq "round 2: the EXCHANGE was waiting on the lock when the server was killed" "$seen" "0"
crash_restart
eq "round 2: the server is up again" "$(q "SELECT 1")" "1"
echo "# state after the crash: $(q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't_archive' AND TABLE_NAME LIKE 'm2\_p%'") archive table(s) of m2, the partitions of m2: $(parts t m2 | cut -c1-60)..."
eq "round 2 after the crash: no row lost or twice (table plus archive tables)" "$(sum_all m2)" "$WANT2"
out=$(q "CALL partman.run_maintenance()" 2>&1)
eq "round 2: the next run_maintenance runs without an error" "$(grep -c '^ERROR' <<< "$out" | tr -d ' ')" "0"
eq "round 2 converged: no row lost or twice" "$(sum_all m2)" "$WANT2"
eq "round 2 converged: the daily partitions follow each other" "$(crash_contiguous t m2)" "1"
eq "round 2 converged: none older than 5 days left in the table" "$(q "SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'm2' AND PARTITION_NAME REGEXP '^p[0-9]{8}\$' AND PARTITION_NAME < CONCAT('p', DATE_FORMAT(CURDATE() - INTERVAL 5 DAY, '%Y%m%d'))")" "0"
LAYOUT="$(parts t m2)"; ARCH="$(archives m2)"
out=$(q "CALL partman.run_maintenance()" 2>&1)
eq "round 2: a further run is clean and changes nothing" "$(grep -c '^ERROR' <<< "$out" | tr -d ' ')/$([[ "$(parts t m2)" == "$LAYOUT" && "$(archives m2)" == "$ARCH" ]] && echo same)" "0/same"
eq "round 2: part_log has no error row since the crash" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error' AND id > $LOGMARK")" "0"

tap_finish
