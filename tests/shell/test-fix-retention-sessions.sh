#!/usr/bin/env bash
# Manual drops and retention with more than one session: the long transaction check, no further partitions after a
# lock timeout, rows written between EXCHANGE and DROP are kept (also between two attempts of the DROP), and a dry
# run returns only its own statements. A trigger on part_log pauses the run at a chosen row.
# Usage: test-fix-retention-sessions.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-retention-sessions.sh <container>}"
source "$(dirname "$0")/../lib.sh"

# mk name: id table, rows 1, 15, 25, 35; partitions p0 p10 p20 p30 p40 p50 pmax
mk() {
  q "CREATE TABLE t.$1 (id INT NOT NULL PRIMARY KEY)"
  q "CALL partman.create_parent('t.$1', 'id', 'id', '10', 2)"
  q "INSERT INTO t.$1 VALUES (1), (15), (25), (35); CALL partman.run_maintenance_table('t.$1', NULL, FALSE)"
  q "UPDATE partman.part_config SET long_trx_threshold = 0, lock_retry_sleep = 0, lock_wait_timeout = 1,
       lock_retries = 0 WHERE table_name = '$1'"
}
# wait_for SQL: until it returns 1
wait_for() { for _ in $(seq 200); do [[ "$(q "$1")" == 1 ]] && return; sleep 0.1; done; }
sleeping() { wait_for "SELECT COUNT(*) > 0 FROM information_schema.PROCESSLIST WHERE STATE = 'User sleep' AND INFO LIKE '%SLEEP($1)%' AND INFO NOT LIKE '%PROCESSLIST%'"; }
release() { local id; for id in $(q "SELECT ID FROM information_schema.PROCESSLIST WHERE INFO LIKE '%SLEEP($1)%' AND INFO NOT LIKE '%PROCESSLIST%'"); do q "KILL CONNECTION $id" >/dev/null 2>&1; done; }
# pause CONDITION SECONDS: sleep before a part_log row that matches is written
pause() { q "DROP TRIGGER IF EXISTS partman.tap_boom"; q "CREATE TRIGGER partman.tap_boom BEFORE INSERT ON partman.part_log FOR EACH ROW
  SET @x = IF($1, SLEEP($2), 0)"; }

tap_plan 16

# 1. a transaction holds a metadata lock
mk lk
q "UPDATE partman.part_config SET long_trx_threshold = 1 WHERE table_name = 'lk'"
ps_on=$(q "SELECT @@performance_schema")
q "BEGIN; SELECT COUNT(*) FROM t.lk; DO SLEEP(41); COMMIT;" >/dev/null 2>&1 &
sleeping 41; sleep 2.2
out=$(q "CALL partman.drop_partition_id('t.lk', '10', 1, NULL, FALSE)" 2>&1); rc=$?
if [[ "$ps_on" == 1 ]]; then
  if (( rc != 0 )) && grep -q "partman: retention failed: session .* holds a metadata lock" <<< "$out"; then pass "manual drop refused"
  else fail "manual drop refused" "exit $rc" "$out"; fi
  out=$(q "SET time_zone = '-05:00'; CALL partman.drop_partition_id('t.lk', '10', 1, NULL, FALSE)" 2>&1); rc=$?
  if (( rc != 0 )) && grep -q "partman: retention failed: session .* holds a metadata lock" <<< "$out"; then pass "and from a session in another time zone"
  else fail "and from a session in another time zone" "exit $rc" "$out"; fi
  eq "no statement ran" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'lk' AND action = 'retention'")" "0"
else
  skip "manual drop refused" "performance_schema off"; skip "and from a session in another time zone" "performance_schema off"; skip "no statement ran" "performance_schema off"
  q "TRUNCATE partman.part_log"
fi
do_sql "a dry run is not refused" "CALL partman.drop_partition_id('t.lk', '10', 0, NULL, TRUE)"

# 2. check off: the EXCHANGE times out, the later partitions are left for the next run
q "UPDATE partman.part_config SET long_trx_threshold = 0 WHERE table_name = 'lk'"
q "TRUNCATE partman.part_log"
q "CALL partman.drop_partition_id('t.lk', '10', 1, NULL, FALSE)" >/dev/null 2>&1
eq "one lock timeout, not one per partition" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'lk' AND status = 'error' AND message LIKE '%errno 1205%'")" "1"
release 41; wait

# 3. a row written right after the EXCHANGE
mk w
pause "NEW.status = 'ok' AND NEW.statement LIKE '%EXCHANGE PARTITION%'" 3
q "CALL partman.drop_partition_id('t.w', '20', 1, NULL, FALSE)" >/tmp/w.$$ 2>&1 &
drop=$!
sleeping 3
do_sql "late row accepted" "INSERT INTO t.w VALUES (2)"
wait "$drop"; rc=$?
q "DROP TRIGGER partman.tap_boom"
if (( rc != 0 )) && grep -q "partman: retention failed: partition p0 not dropped" /tmp/w.$$; then pass "the drop is refused"
else fail "the drop is refused" "exit $rc" "$(cat /tmp/w.$$)"; fi
rm -f /tmp/w.$$
eq "the late row is still there" "$(q "SELECT COUNT(*) FROM t.w WHERE id = 2")" "1"
eq "the expired row is in the archive" "$(q "SELECT id FROM t.w_p0")" "1"

# 4. a row written while the DROP waits for its next attempt. The trigger takes a named lock before each pause, so
# that the test knows which of the two pauses the run is in.
mk r
q "UPDATE partman.part_config SET lock_retries = 2 WHERE table_name = 'r'"
q "DROP TRIGGER IF EXISTS partman.tap_boom"
q "CREATE TRIGGER partman.tap_boom BEFORE INSERT ON partman.part_log FOR EACH ROW
  SET @x = IF(NEW.status = 'ok' AND NEW.statement LIKE '%EXCHANGE PARTITION%', GET_LOCK('tap_exchange', 0) + SLEEP(4),
              IF(NEW.status = 'retry', GET_LOCK('tap_retry', 0) + SLEEP(6), 0))"
q "CALL partman.drop_partition_id('t.r', '20', 1, NULL, FALSE)" >/dev/null 2>&1 &
drop=$!
wait_for "SELECT IS_FREE_LOCK('tap_exchange') = 0"
# holds the metadata lock, so the first DROP times out
q "BEGIN; SELECT COUNT(*) FROM t.r; DO SLEEP(42); COMMIT;" >/dev/null 2>&1 &
wait_for "SELECT IS_FREE_LOCK('tap_retry') = 0"
release 42
do_sql "late row accepted between attempts" "INSERT INTO t.r VALUES (3)"
wait "$drop"
q "DROP TRIGGER partman.tap_boom"
wait
eq "the DROP was retried" "$(q "SELECT COUNT(*) > 0 FROM partman.part_log WHERE table_name = 'r' AND status = 'retry' AND statement LIKE '%DROP PARTITION%'")" "1"
eq "the row written between attempts is still there" "$(q "SELECT COUNT(*) FROM t.r WHERE id = 3")" "1"

# 5. a dry run returns its own statements only
mk d
pause "NEW.status = 'dry_run'" 5
q "SET @partman_quiet = 0; CALL partman.drop_partition_id('t.d', '10', 0, NULL, TRUE)" >/tmp/d.$$ 2>&1 &
drop=$!
sleeping 5
# what a concurrent maintenance run and a concurrent premake would log
do_sql "rows of other sessions" "INSERT INTO partman.part_log (logged_at, config_id, table_schema, table_name, action, status, statement, run_id)
  SELECT NOW(3), id, 't', 'd', a.action, 'ok', a.stmt, a.run_id FROM partman.part_config,
    (SELECT 'create_partition' AS action, 'OTHER premake' AS stmt, NULL AS run_id UNION ALL SELECT 'retention', 'OTHER maintenance', 7) AS a
   WHERE table_name = 'd'"
wait "$drop"
q "DROP TRIGGER partman.tap_boom"
eq "the dry run returned its statement" "$(grep -c 'DROP PARTITION' /tmp/d.$$)" "1"
eq "and nothing of the others" "$(grep -c 'OTHER' /tmp/d.$$)" "0"
rm -f /tmp/d.$$
eq "lock free at the end" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "1"
tap_finish
