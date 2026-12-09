#!/usr/bin/env bash
# convert_cutover and a transaction left open on the table. The open transaction holds a metadata lock that the RENAME
# waits for; with lock_wait_timeout short (and lock_retries 1, lock_retry_sleep 1 in part_config) the call gives up
# cleanly: it raises "cutover aborted, no name changed", both names, the data and part_config are as they were, the
# attempts are in part_log (one retry, one error), the locks of the call are released, and the same call succeeds once the
# transaction has ended.
# Usage: test-conv-cutover-lock-wait.sh <container>   (PW in the environment)
C="${1:?usage: test-conv-cutover-lock-wait.sh <container>}"
source "$(dirname "$0")/../lib.sh"

tap_plan 15
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
START_DAY="$(q "SELECT CURDATE() - INTERVAL 5 DAY")"
partitioned() { q "SELECT COUNT(*) > 0 FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = '$1' AND PARTITION_NAME IS NOT NULL"; }

q "CREATE TABLE t.lw (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id))"
q "INSERT INTO t.lw (created_at, v) SELECT NOW() - INTERVAL (a.N + 10 * b.N) HOUR, a.N + 10 * b.N
     FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a,
          (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) b"
q "CREATE TABLE t.lw_new LIKE t.lw"
q "ALTER TABLE t.lw_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at)"
q "CALL partman.create_partition('t.lw_new', 'created_at', '1 day', '{\"start_partition\": \"$START_DAY\", \"premake\": 2}')"
q "CALL partman.partition_data_proc('t.lw_new', 't.lw', '{\"batch_size\": 50}')"
q "UPDATE partman.part_config SET lock_retries = 1, lock_retry_sleep = 1 WHERE table_name = 'lw_new'"
eq "setup: lw_new holds the 100 rows" "$(q "SELECT COUNT(*) FROM t.lw_new")" "100"

# the holder: a transaction that has read t.lw and stays open for 15 seconds
q "START TRANSACTION; SELECT COUNT(*) FROM t.lw; SELECT SLEEP(15); COMMIT" > "$WORK/holder.out" 2>&1 &
holder=$!
for _ in $(seq 100); do
  [[ "$(q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE INFO LIKE 'SELECT SLEEP(15)%'")" -ge 1 ]] && break
  sleep 0.1
done

start=$(date +%s)
out=$(q "CALL partman.convert_cutover('t.lw', 't.lw_new', '{\"lock_wait_timeout\": 1}')" 2>&1)
elapsed=$(( $(date +%s) - start ))
if grep -q 'partman: cutover aborted, no name changed' <<< "$out"; then pass "the call aborts with 'cutover aborted, no name changed'"; else fail "the call aborts cleanly" "$out"; fi
if grep -q 'Lock wait timeout' <<< "$out"; then pass "and names the lock wait timeout"; else fail "names the lock wait timeout" "$out"; fi
eq "two attempts one second apart: it took 3 to 12 seconds" "$([[ $elapsed -ge 3 && $elapsed -le 12 ]] && echo yes)" "yes"
eq "lw is still the plain table" "$(partitioned lw)" "0"
eq "lw_new is still the partitioned one" "$(partitioned lw_new)" "1"
eq "no half-done rename: lw_old does not exist" "$(q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'lw_old'")" "0"
eq "lw has its 100 rows" "$(q "SELECT COUNT(*) FROM t.lw")" "100"
eq "part_config still names lw_new" "$(q "SELECT table_name FROM partman.part_config")" "lw_new"
eq "part_log: one retry and one error of the RENAME" "$(q "SELECT CONCAT(SUM(status = 'retry'), '/', SUM(status = 'error')) FROM partman.part_log WHERE action = 'convert_cutover' AND statement LIKE 'RENAME TABLE%'")" "1/1"
eq "the failure of the call is logged" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'convert_cutover' AND status = 'error' AND message LIKE 'failed, no name changed%'")" "1"
eq "the maintenance lock was released" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "1"
wait "$holder"

# the same call once nothing holds the table
out=$(q "CALL partman.convert_cutover('t.lw', 't.lw_new', '{\"lock_wait_timeout\": 1}')" 2>&1)
eq "after the transaction ended the same call succeeds" "$(grep -c ERROR <<< "$out" | tr -d ' ')" "0"
eq "and lw is the partitioned table" "$(partitioned lw)" "1"
eq "with part_config naming it" "$(q "SELECT table_name FROM partman.part_config")" "lw"

tap_finish
