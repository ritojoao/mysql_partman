#!/usr/bin/env bash
# Server crash (kill -9 of mysqld/mariadbd) in the middle of partition_data_proc, in its two forms, and the same call again.
# A: the copy of a plain table into a partitioned one. B: the drain of pmax (REORGANIZE slices).
# After the restart: only whole batches landed, no row lost or twice (count and CRC32 sum), the marker and the position
# of part_config survived, the same call resumes and ends with the exact result, the partitions follow each other, nothing
# is left in pmax and run_maintenance_table runs clean afterwards.
# The test starts a server of its own on its own volume (tests/shell/crash-lib.sh) and removes it on exit.
# Usage: test-crash-resume.sh <container of the suite>   (PW in the environment)
SUITE_C="${1:?usage: test-crash-resume.sh <container>}"
source "$(dirname "$0")/../lib.sh"
source "$(dirname "$0")/crash-lib.sh"

tap_plan 28
if ! crash_boot "$SUITE_C" resume; then fail "own server started and product installed"; tap_finish; exit 0; fi
pass "own server $(q 'SELECT VERSION()') started, product installed"

# ---- A: copy of a plain table ---------------------------------------------------------------------------------------
START_DAY="$(q "SELECT CURDATE() - INTERVAL 10 DAY")"
q "CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id), KEY ix_v (v))"
q "INSERT INTO t.ev (created_at, v) SELECT NOW() - INTERVAL n MINUTE, n FROM $(crash_seq 3000)"
q "CREATE TABLE t.ev_new LIKE t.ev"
q "ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at)"
q "CALL partman.create_partition('t.ev_new', 'created_at', '1 day', '{\"start_partition\": \"$START_DAY\", \"premake\": 2}')"
WANT_A="$(crash_sum t.ev)"
eq "A setup: 3000 rows in the source" "${WANT_A%%/*}" "3000"

q "CALL partman.partition_data_proc('t.ev_new', 't.ev', '{\"batch_size\": 100, \"sleep\": 1}')" >/dev/null 2>&1 &
bg=$!
crash_sleep_until '[[ "$(q "SELECT COUNT(*) FROM t.ev_new" 2>/dev/null)" -ge 200 ]]' 300
before_kill="$(q "SELECT COUNT(*) FROM t.ev_new")"
crash_kill
wait "$bg" 2>/dev/null
eq "A: the server was killed while the copy ran (some rows, not all)" "$([[ $before_kill -ge 200 && $before_kill -lt 3000 ]] && echo yes)" "yes"
crash_restart
eq "A: the server is up again" "$(q "SELECT 1")" "1"
copied="$(q "SELECT COUNT(*) FROM t.ev_new")"
eq "A: some rows copied, not all" "$([[ $copied -ge 100 && $copied -lt 3000 ]] && echo yes)" "yes"
eq "A: only whole batches landed" "$((copied % 100))" "0"
eq "A: the rows copied are the first ones by key: no gap" "$(q "SELECT MAX(id) - MIN(id) + 1 = COUNT(*) FROM t.ev_new")" "1"
eq "A: the source is untouched" "$(crash_sum t.ev)" "$WANT_A"
eq "A: marker and position survived the crash" "$(q "SELECT CONCAT(partition_data_in_progress, '/', partition_data_position IS NOT NULL) FROM partman.part_config WHERE table_name = 'ev_new'")" "1/1"
eq "A: the data lock is free" "$(q "SELECT IS_FREE_LOCK(CONCAT('partman_data_', id)) FROM partman.part_config WHERE table_name = 'ev_new'")" "1"
out=$(q "CALL partman.partition_data_proc('t.ev_new', 't.ev', '{\"batch_size\": 100}')" 2>&1)
eq "A: the same call resumes without an error" "$out" ""
eq "A: count and checksum equal the source" "$(crash_sum t.ev_new)" "$WANT_A"
eq "A: no id twice" "$(q "SELECT COUNT(*) - COUNT(DISTINCT id) FROM t.ev_new")" "0"
eq "A: marker and position cleared" "$(q "SELECT CONCAT(partition_data_in_progress, '/', partition_data_position IS NULL) FROM partman.part_config WHERE table_name = 'ev_new'")" "0/1"
eq "A: nothing in pmax" "$(q "SELECT COUNT(*) FROM t.ev_new PARTITION (pmax)")" "0"
eq "A: the daily partitions follow each other" "$(crash_contiguous t ev_new)" "1"
out=$(q "CALL partman.run_maintenance_table('t.ev_new', NULL, 0)" 2>&1)
eq "A: run_maintenance_table runs clean" "$out" ""
eq "A: part_log has no error row" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error'")" "0"

# ---- B: drain of pmax -----------------------------------------------------------------------------------------------
START_DAY="$(q "SELECT CURDATE() - INTERVAL 2 DAY")"
q "CREATE TABLE t.dr (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id, created_at))"
q "CALL partman.create_partition('t.dr', 'created_at', '1 day', '{\"start_partition\": \"$START_DAY\", \"premake\": 1}')"
q "INSERT INTO t.dr (created_at, v) SELECT NOW() + INTERVAL (3 + n % 20) DAY + INTERVAL n SECOND, n FROM $(crash_seq 3000)"
WANT_B="$(crash_sum t.dr)"
eq "B setup: 3000 rows, all in pmax" "$(q "SELECT COUNT(*) FROM t.dr PARTITION (pmax)")" "3000"
q "CALL partman.partition_data_proc('t.dr', NULL, '{\"batch_size\": 300, \"sleep\": 2}')" >/dev/null 2>&1 &
bg=$!
crash_sleep_until '[[ "$(q "SELECT COUNT(*) FROM t.dr PARTITION (pmax)" 2>/dev/null)" -lt 3000 ]]' 300
crash_kill
wait "$bg" 2>/dev/null
crash_restart
eq "B: the server is up again" "$(q "SELECT 1")" "1"
eq "B: no row lost or twice (count and checksum)" "$(crash_sum t.dr)" "$WANT_B"
eq "B: the marker survived the crash" "$(q "SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = 'dr'")" "1"
out=$(q "CALL partman.partition_data_proc('t.dr', NULL, '{\"batch_size\": 300}')" 2>&1)
eq "B: the same call finishes without an error" "$out" ""
eq "B: count and checksum equal the original" "$(crash_sum t.dr)" "$WANT_B"
eq "B: pmax is empty" "$(q "SELECT COUNT(*) FROM t.dr PARTITION (pmax)")" "0"
eq "B: the daily partitions follow each other" "$(crash_contiguous t dr)" "1"
eq "B: marker cleared" "$(q "SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = 'dr'")" "0"
out=$(q "CALL partman.run_maintenance_table('t.dr', NULL, 0)" 2>&1)
eq "B: run_maintenance_table runs clean" "$out" ""

tap_finish
