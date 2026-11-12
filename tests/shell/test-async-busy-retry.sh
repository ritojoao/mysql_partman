#!/usr/bin/env bash
# Async worker and a table busy with a manual partition_data_proc or undo_partition_proc: another session holds
# GET_LOCK('partman_data_<id>'), so partition_data_proc raises 'another partition_data_proc or undo_partition_proc
# is running'. The worker must not fail the job: it goes back to pending with a message that says it will retry,
# part_log gets an 'ok' row, and once the lock is released the next run finishes the job. The lock cannot be taken in
# the test's own session (MySQL lets a session take its own lock again), hence a second session in the background.
# Usage: test-async-busy-retry.sh <container>   (PW in the environment)
C="${1:?usage: test-async-busy-retry.sh <container>}"
source "$(dirname "$0")/../lib.sh"

tap_plan 8
q "CREATE TABLE t.abr (id INT NOT NULL PRIMARY KEY)"
do_sql "create_parent abr" "CALL partman.create_parent('t.abr', 'id', 'id', '10', 1)"
q "INSERT INTO t.abr VALUES (35)"
q "CALL partman.partition_data_async('t.abr', NULL)"
job=$(q "SELECT MAX(id) FROM partman.part_async_queue")
mid=$(q "SELECT id FROM partman.part_config WHERE table_name = 'abr'")

# Session B plays a manual partition_data_proc run: it holds partman_data_<id>.
q "SELECT GET_LOCK('partman_data_$mid', 10); DO SLEEP(8); SELECT RELEASE_LOCK('partman_data_$mid');" >/dev/null 2>&1 &
holder=$!
for _ in $(seq 100); do [ "$(q "SELECT IS_FREE_LOCK('partman_data_$mid')")" = 0 ] && break; sleep 0.1; done
eq "session B holds the table lock" "$(q "SELECT IS_FREE_LOCK('partman_data_$mid')")" "0"

do_sql "the worker run returns" "CALL partman.partition_data_async_run()"
eq "the job is pending again, runs 1" "$(q "SELECT CONCAT(status, ' ', runs) FROM partman.part_async_queue WHERE id = $job")" "pending 1"
eq "the message says it will retry" "$(q "SELECT message LIKE '%will retry%' FROM partman.part_async_queue WHERE id = $job")" "1"
eq "part_log has the ok row 'waits: the table is busy'" \
   "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'ok' AND message LIKE 'async job $job waits: the table is busy%'")" "1"

wait "$holder"
q "CALL partman.partition_data_async_run()" >/dev/null 2>&1
eq "after the lock is released the job is done" "$(q "SELECT status FROM partman.part_async_queue WHERE id = $job")" "done"
eq "the worker lock is free" "$(q "SELECT IS_FREE_LOCK('partman.async_worker')")" "1"
tap_finish
