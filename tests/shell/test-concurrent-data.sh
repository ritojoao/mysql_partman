#!/usr/bin/env bash
# A second partition_data_proc or undo_partition_proc for a table whose copy is running is refused, and the
# running copy is not disturbed. Session A runs a slow copy (sleep between batches); session B tries.
# Usage: test-concurrent-data.sh <container>   (PW in the environment)
C="${1:?usage: test-concurrent-data.sh <container>}"
source "$(dirname "$0")/../lib.sh"

tap_plan 9
q "CREATE TABLE t.src (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id))"
q "INSERT INTO t.src VALUES (1, '2026-11-10 01:00:00'), (2, '2026-11-10 02:00:00'), (3, '2026-11-10 03:00:00')"
q "CREATE TABLE t.dst (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))"
do_sql "create_partition" "CALL partman.create_partition('t.dst', 'created_at', '1 day', '{\"start_partition\": \"2026-11-10\", \"premake\": 1}')"

# Session A: three batches with 3 seconds between them, so the lock is held for about 9 seconds.
q "CALL partman.partition_data_proc('t.dst', 't.src', '{\"batch_size\": 1, \"sleep\": 3}')" >/dev/null 2>&1 &
holder=$!
sleep 3
eq "session A holds the lock" "$(q "SELECT IS_FREE_LOCK(CONCAT('partman_data_', (SELECT id FROM partman.part_config WHERE table_name = 'dst')))")" "0"

out=$(q "CALL partman.partition_data_proc('t.dst', 't.src', NULL)" 2>&1)
if grep -q 'partman: another partition_data_proc or undo_partition_proc is running for this table' <<< "$out"; then
  pass "second partition_data_proc refused"
else
  fail "second partition_data_proc refused" "$out"
fi
out=$(q "CALL partman.partition_data_proc('t.dst', NULL, NULL)" 2>&1)
if grep -q 'partman: another partition_data_proc or undo_partition_proc is running\|partman: an unfinished source run exists' <<< "$out"; then
  pass "a pmax drain is refused while the copy runs"
else
  fail "a pmax drain is refused while the copy runs" "$out"
fi
out=$(q "CALL partman.undo_partition_proc('t.dst', 't.src', NULL)" 2>&1)
if grep -q 'partman: partition_data_proc has not finished' <<< "$out"; then
  pass "undo_partition_proc refused while the copy runs"
else
  fail "undo_partition_proc refused while the copy runs" "$out"
fi
eq "the refusals keep the marker" "$(q "SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = 'dst'")" "1"

wait "$holder"
eq "the running copy finished" "$(q "SELECT COUNT(*) FROM t.dst")" "3"
eq "marker cleared" "$(q "SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = 'dst'")" "0"
eq "lock released" "$(q "SELECT IS_FREE_LOCK(CONCAT('partman_data_', (SELECT id FROM partman.part_config WHERE table_name = 'dst')))")" "1"
tap_finish
