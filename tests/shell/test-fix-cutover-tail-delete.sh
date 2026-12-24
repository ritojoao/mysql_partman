#!/usr/bin/env bash
# convert_cutover with a primary key that does not increase (tenant_id, id): the tail runs after the RENAME, while the
# application already deletes from the live table. A deleted row must not be inserted again, forward or rollback.
# A trigger holds the tail on a gate lock, so the DELETE lands between the RENAME and the copy of the higher keys.
# Usage: test-fix-cutover-tail-delete.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-cutover-tail-delete.sh <container>}"
source "$(dirname "$0")/../lib.sh"

OUT=$(mktemp)
trap 'rm -f "$OUT"' EXIT
tap_plan 10
q "CREATE TABLE t.mt (tenant_id INT NOT NULL, id INT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (tenant_id, id))"
q "INSERT INTO t.mt VALUES (1, 1, '2026-11-08 10:00:00'), (100, 1, '2026-11-09 10:00:00'), (100, 2, '2026-11-09 11:00:00')"
q "CREATE TABLE t.mt_new LIKE t.mt"
q "ALTER TABLE t.mt_new DROP PRIMARY KEY, ADD PRIMARY KEY (tenant_id, id, created_at)"
q "CALL partman.create_partition('t.mt_new', 'created_at', '1 day', '{\"start_partition\": \"2026-11-08\", \"premake\": 2}')"
q "INSERT INTO t.mt_new SELECT * FROM t.mt"

# gated <table that will be live> <call options> <key deleted while the tail waits>
gated() {
  local out
  q "CREATE TRIGGER t.gate BEFORE INSERT ON t.$1 FOR EACH ROW SET @g = IF(GET_LOCK('gate', 60), RELEASE_LOCK('gate'), 0)"
  q "SELECT GET_LOCK('gate', 5), SLEEP(120)" >/dev/null 2>&1 &
  wait_for "SELECT IS_USED_LOCK('gate') IS NOT NULL" 1
  q "CALL partman.convert_cutover('t.mt', 't.mt_new', '$2')" > "$OUT" 2>&1 &
  local call=$!
  wait_for "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE STATE = 'User lock'" 1
  q "DELETE FROM t.mt WHERE tenant_id = 100 AND id = $3"
  q "KILL $(q "SELECT IS_USED_LOCK('gate')")"
  wait "$call"
  out=$(cat "$OUT")
  wait
  q "DROP TRIGGER t.gate"
  printf '%s' "$out"
}
wait_for() {
  local i
  for ((i = 0; i < 300; i++)); do
    [ "$(q "$1")" = "$2" ] && return 0
    sleep 0.1
  done
  fail "timeout waiting for: $1"
}

q "INSERT INTO t.mt VALUES (1, 2, '2026-11-10 09:00:00')"
out=$(gated mt_new '{"pre_verify": false, "batch_size": 1}' 1)
eq "forward: the delete leaves a difference that the verification reports" "$(grep -c 'verification failed after the swap' <<< "$out")" "1"
eq "forward: the late row is copied" "$(q "SELECT COUNT(*) FROM t.mt WHERE tenant_id = 1 AND id = 2")" "1"
eq "forward: the deleted row stays deleted" "$(q "SELECT COUNT(*) FROM t.mt WHERE tenant_id = 100 AND id = 1")" "0"
eq "forward: one tail row" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE message LIKE 'tail: 1 rows%'")" "1"
eq "forward: nothing else is missing" "$(q "SELECT COUNT(*) FROM t.mt")" "3"

q "INSERT INTO t.mt VALUES (1, 3, '2026-11-10 10:00:00')"
out=$(gated mt_old '{"rollback": true, "batch_size": 1}' 2)
eq "rollback: the delete leaves a difference that the verification reports" "$(grep -c 'rollback done but the tables differ' <<< "$out")" "1"
eq "rollback: the row written to the partitioned table is copied back" "$(q "SELECT COUNT(*) FROM t.mt WHERE tenant_id = 1 AND id = 3")" "1"
eq "rollback: the row deleted from the plain table stays deleted" "$(q "SELECT COUNT(*) FROM t.mt WHERE tenant_id = 100 AND id = 2")" "0"
eq "rollback: part_config names mt_new" "$(q "SELECT table_name FROM partman.part_config")" "mt_new"
# the parked table keeps the deleted row; only the new row was copied
eq "rollback: one row copied back" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE message LIKE 'tail: 1 rows copied from mt_new%'")" "1"
tap_finish
