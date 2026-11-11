#!/usr/bin/env bash
# lock_wait_timeout and retry while another session holds a metadata lock.
# Usage: test-lock-retry.sh <container>   (PW in the environment)
C="${1:?usage: test-lock-retry.sh <container>}"
source "$(dirname "$0")/../lib.sh"

tap_plan 8
q "CREATE TABLE t.locked (id INT NOT NULL PRIMARY KEY)"
do_sql "create_parent" "CALL partman.create_parent('t.locked', 'id', 'id', '10', 1)"
q "UPDATE partman.part_config SET premake = 3, lock_wait_timeout = 1, lock_retries = 2, lock_retry_sleep = 1
    WHERE table_name = 'locked'"

q "BEGIN; SELECT COUNT(*) FROM t.locked; DO SLEEP(10); COMMIT;" >/dev/null 2>&1 &
holder=$!
sleep 2
t0=$SECONDS
do_sql "maintenance while locked" "CALL partman.run_maintenance_table('t.locked', NULL, FALSE)"
took=$((SECONDS - t0))
eq "two retries logged" "$(logs locked retry)" "2"
eq "then an error" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'locked'
                           AND status = 'error' AND message LIKE '%errno 1205%'")" "1"
# 3 attempts x lock_wait_timeout 1s + 2 sleeps of 1s = about 5s. MariaDB measured 9s: its ALTER TABLE can wait
# on the metadata lock more than once per attempt (shared-upgradable, then exclusive), each wait bounded by
# lock_wait_timeout, so each attempt costs up to about 2x. MySQL keeps the strict upper bound.
max_took=8
if [[ "$(q "SELECT VERSION() LIKE '%MariaDB%'")" == "1" ]]; then max_took=11; fi
if (( took >= 3 && took <= max_took )); then pass "gave up in ${took}s"; else fail "gave up in ${took}s, expected 3-${max_took}s"; fi
eq "layout unchanged" "$(parts t locked)" "p0,p10,pmax"

wait "$holder"
do_sql "maintenance after the lock is gone" "CALL partman.run_maintenance_table('t.locked', NULL, FALSE)"
eq "layout applied" "$(parts t locked)" "p0,p10,p20,p30,pmax"
tap_finish
