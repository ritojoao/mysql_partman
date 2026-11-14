#!/usr/bin/env bash
# A table that cannot be altered because another session holds a metadata lock on it (lock_wait_timeout runs out)
# does not abort run_maintenance for the other tables: the error is logged with the table, the run returns
# normally, and the table is maintained by the next run once the lock is gone (pg_partman #860).
# Usage: test-mnt-lock-isolation.sh <container>   (PW in the environment)
C="${1:?usage: test-mnt-lock-isolation.sh <container>}"
source "$(dirname "$0")/../lib.sh"

tap_plan 13
start=$(q "SELECT DATE_FORMAT(CURDATE() - INTERVAL 2 DAY, '%Y-%m-%d')")
for n in lk1 lk2 lk3; do
  q "CREATE TABLE t.$n (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c))"
  q "CALL partman.create_partition('t.$n', 'c', '1 day', '{\"premake\": 1, \"start_partition\": \"$start\"}')" >/dev/null
done
# lk1 is the first table of the run (lowest id); it is the one that is locked. lk2 and lk3 come after it.
q "UPDATE partman.part_config SET premake = 4, lock_wait_timeout = 1, lock_retries = 1, lock_retry_sleep = 1"
want=$(q "SELECT DATE_FORMAT(CURDATE() + INTERVAL 4 DAY, 'p%Y%m%d')")
has() { q "SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = '$1' AND PARTITION_NAME = '$want'"; }
eq "setup: the premake partition does not exist yet" "$(has lk1)$(has lk2)$(has lk3)" "000"

# Session A holds a shared metadata lock on lk1 (open transaction); a kill ends it.
q "BEGIN; SELECT COUNT(*) FROM t.lk1; DO SLEEP(60); COMMIT;" >/dev/null 2>&1 &
holder=$!
for _ in $(seq 100); do
  [[ "$(q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE INFO LIKE '%SLEEP(60)%' AND INFO NOT LIKE '%PROCESSLIST%'")" == 1 ]] && break
  sleep 0.1
done
release() {
  local id
  id=$(q "SELECT ID FROM information_schema.PROCESSLIST WHERE INFO LIKE '%SLEEP(60)%' AND INFO NOT LIKE '%PROCESSLIST%'")
  [[ -n "$id" ]] && q "KILL CONNECTION $id" >/dev/null 2>&1
  return 0
}
trap release EXIT

t0=$SECONDS
out=$(q "CALL partman.run_maintenance()" 2>&1); rc=$?
took=$((SECONDS - t0))
eq "run_maintenance exits 0 although lk1 is locked" "$rc" "0"
[[ -n "$out" && "$rc" != 0 ]] && echo "# $out"
eq "lk2 maintained" "$(has lk2)" "1"
eq "lk3 maintained" "$(has lk3)" "1"
eq "lk1 not changed" "$(has lk1)" "0"
eq "the failure is logged for lk1 with errno 1205" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'lk1' AND status = 'error' AND message LIKE '%1205%'")" "1"
eq "the retry is logged for lk1" "$(logs lk1 retry)" "1"
eq "no error for the tables that worked" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name IN ('lk2', 'lk3') AND status IN ('error', 'retry')")" "0"
eq "only the others record a last run" "$(q "SELECT GROUP_CONCAT(table_name ORDER BY table_name) FROM partman.part_config WHERE maintenance_last_run IS NOT NULL")" "lk2,lk3"
eq "status view: lk1 error, lk2 ok" "$(q "SELECT GROUP_CONCAT(CONCAT(table_name, '=', last_status) ORDER BY table_name) FROM partman.status")" "lk1=error,lk2=ok,lk3=ok"
eq "lock released" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "1"
# 2 attempts x lock_wait_timeout 1 s + one pause of 1 s is about 3 s; MariaDB can wait twice per attempt.
max_took=10
if is_mariadb; then max_took=14; fi
if (( took <= max_took )); then pass "the run took ${took}s, bounded by the lock timeout"; else fail "the run took ${took}s, expected at most ${max_took}s"; fi

release
wait "$holder" 2>/dev/null
q "CALL partman.run_maintenance()" >/dev/null 2>&1
eq "after the lock is gone lk1 is maintained" "$(has lk1)" "1"
tap_finish
