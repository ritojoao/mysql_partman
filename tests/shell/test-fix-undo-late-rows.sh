#!/usr/bin/env bash
# undo_partition_proc and a row that arrives late: a writer inserts into the empty oldest partition and commits
# only when the procedure's DDL is already waiting for it. The row must survive, the run must stop and resume.
# Usage: test-fix-undo-late-rows.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-undo-late-rows.sh <container>}"
source "$(dirname "$0")/../lib.sh"

# wait_for SQL: poll until the count is not 0.
wait_for() { for _ in $(seq 300); do [ "$(q "$1")" != 0 ] && return 0; sleep 0.1; done; return 1; }

tap_plan 11
q "CREATE TABLE t.late (id BIGINT NOT NULL PRIMARY KEY); CREATE TABLE t.late_plain (id BIGINT NOT NULL PRIMARY KEY)"
do_sql "create_partition" "CALL partman.create_partition('t.late', 'id', '10', '{\"premake\": 2}')"
q "INSERT INTO t.late VALUES (15), (16)"

# The gate holds the writer's commit back until it is killed.
q "SELECT GET_LOCK('t_gate', 10); DO SLEEP(90);" >/dev/null 2>&1 &
gate=$!
wait_for "SELECT IS_USED_LOCK('t_gate') IS NOT NULL"
q "BEGIN; INSERT INTO t.late VALUES (1); SELECT GET_LOCK('t_gate', 80); COMMIT;" >/dev/null 2>&1 &
writer=$!
wait_for "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE STATE = 'User lock'"
eq "the writer holds an uncommitted row" "$(q "SELECT COUNT(*) FROM t.late WHERE id = 1")" "0"

out_file=$(mktemp)
q "CALL partman.undo_partition_proc('t.late', 't.late_plain', '{\"lock_wait_timeout\": 60}')" >"$out_file" 2>&1 &
undo=$!
if wait_for "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE STATE = 'Waiting for table metadata lock' AND INFO LIKE 'ALTER TABLE%'"; then
  pass "the procedure's ALTER TABLE waits for the writer"
else fail "the procedure's ALTER TABLE waits for the writer" "$(cat "$out_file")"; fi
q "KILL CONNECTION $(q "SELECT IS_USED_LOCK('t_gate')")" >/dev/null 2>&1
wait "$gate" "$writer" 2>/dev/null
wait "$undo"; rc=$?

eq "the late row survives" "$(q "SELECT (SELECT COUNT(*) FROM t.late WHERE id = 1) + (SELECT COUNT(*) FROM t.late_plain WHERE id = 1)")" "1"
if (( rc != 0 )) && grep -q "partman: rows arrived while moving" "$out_file"; then pass "the run stops with an error"
else fail "the run stops with an error" "exit $rc" "$(cat "$out_file")"; fi
rm -f "$out_file"
eq "still managed, undo unfinished" "$(q "SELECT undo_in_progress FROM partman.part_config WHERE table_name = 'late'")" "1"
eq "the other rows were moved" "$(q "SELECT COUNT(*) FROM t.late_plain WHERE id IN (15, 16)")" "2"
do_sql "run again" "CALL partman.undo_partition_proc('t.late', 't.late_plain', NULL)"
eq "all rows in the target" "$(q "SELECT GROUP_CONCAT(id ORDER BY id) FROM t.late_plain")" "1,15,16"
eq "the table is empty" "$(q "SELECT COUNT(*) FROM t.late")" "0"
eq "no longer managed" "$(q "SELECT COUNT(*) FROM partman.part_config WHERE table_name = 'late'")" "0"
tap_finish
