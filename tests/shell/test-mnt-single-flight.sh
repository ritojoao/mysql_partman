#!/usr/bin/env bash
# Maintenance runs one at a time (GET_LOCK 'partman.maintenance'). While a long run is in progress a second
# run_maintenance in another session leaves at once with a skip row and changes nothing. Several sessions that
# start together never deadlock on REORGANIZE PARTITION pmax (MySQL bug 93954, error 1213): no error is logged
# and each partition is created once.
# Usage: test-mnt-single-flight.sh <container>   (PW in the environment)
C="${1:?usage: test-mnt-single-flight.sh <container>}"
source "$(dirname "$0")/../lib.sh"

tap_plan 15
start=$(q "SELECT DATE_FORMAT(CURDATE() - INTERVAL 2 DAY, '%Y-%m-%d')")
for n in sf1 sf2 sf3; do
  q "CREATE TABLE t.$n (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c))"
  q "CALL partman.create_partition('t.$n', 'c', '1 day', '{\"premake\": 1, \"start_partition\": \"$start\"}')" >/dev/null
done
q "UPDATE partman.part_config SET premake = 6"
want=$(q "SELECT DATE_FORMAT(CURDATE() + INTERVAL 6 DAY, 'p%Y%m%d')")
has() { q "SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = '$1' AND PARTITION_NAME = '$want'"; }
eq "setup: nothing premade yet" "$(has sf1)$(has sf2)$(has sf3)" "000"

# Session A: a run that lasts about 6 s (3 tables, a 3 s pause between tables), started through the proc.
q "CALL partman.run_maintenance_proc(3, 0)" >/dev/null 2>&1 &
runner=$!
for _ in $(seq 100); do
  [[ "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" == 0 ]] && break
  sleep 0.1
done
eq "the run in progress holds the lock" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "0"

# Session B: a second run while A is still going.
t0=$SECONDS
out=$(q "CALL partman.run_maintenance()" 2>&1); rc=$?
took=$((SECONDS - t0))
eq "the second run exits 0" "$rc" "0"
if (( took <= 3 )); then pass "and returns at once (${took}s)"; else fail "the second run returned at once, took ${took}s"; fi
eq "a skip row is logged" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'maintenance' AND status = 'skip'")" "1"
eq "the skip row says why" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'maintenance' AND status = 'skip' AND message LIKE '%lock%'")" "1"
eq "the lock is still the first run's" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "0"

wait "$runner" 2>/dev/null
eq "the first run finished all three tables" "$(has sf1)$(has sf2)$(has sf3)" "111"
eq "lock released afterwards" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "1"
eq "one premake row per table, no duplicates" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'premake' AND status = 'ok'")" "3"

# Six sessions start together on tables that need a premake each: REORGANIZE of pmax must not deadlock.
q "UPDATE partman.part_config SET premake = 12"
want=$(q "SELECT DATE_FORMAT(CURDATE() + INTERVAL 12 DAY, 'p%Y%m%d')")
q "TRUNCATE partman.part_log"
pids=()
for _ in 1 2 3 4 5 6; do
  q "CALL partman.run_maintenance()" >/dev/null 2>&1 &
  pids+=($!)
done
for p in "${pids[@]}"; do wait "$p" 2>/dev/null; done
eq "six simultaneous runs: every table reaches the premake" "$(has sf1)$(has sf2)$(has sf3)" "111"
eq "no error logged (no deadlock, no lock timeout)" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status IN ('error', 'retry')")" "0"
eq "each table was premade once" "$(q "SELECT GROUP_CONCAT(n) FROM (SELECT COUNT(*) AS n FROM partman.part_log WHERE action = 'premake' AND status = 'ok' GROUP BY table_name) x")" "1,1,1"
eq "the other sessions were skipped or found nothing to do" "$(q "SELECT COUNT(*) <= 5 FROM partman.part_log WHERE action = 'maintenance' AND status = 'skip'")" "1"
eq "no partition appears twice, layout intact" "$(q "SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'sf1' AND PARTITION_NAME IS NOT NULL")" "$(q "SELECT COUNT(DISTINCT PARTITION_NAME) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'sf1'")"
tap_finish
