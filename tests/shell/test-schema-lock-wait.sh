#!/usr/bin/env bash
# run_maintenance_schema waits for GET_LOCK('partman.maintenance') instead of skipping at once: while another
# session holds the lock for about 3 s, a run for one schema waits, then runs, and logs no skip. A run for all
# schemas still skips at once. With setting schema_lock_wait at 0 the run for one schema skips at once too.
# Usage: test-schema-lock-wait.sh <container>   (PW in the environment)
C="${1:?usage: test-schema-lock-wait.sh <container>}"
skips() { q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'maintenance' AND status = 'skip'"; }
source "$(dirname "$0")/../lib.sh"
# wait until the background session really holds the lock (a fixed sleep is too short under load)
held_lock() { for _ in $(seq 100); do [ "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" = 0 ] && return; sleep 0.1; done; }

tap_plan 16
q "CREATE TABLE t.slw (id INT NOT NULL PRIMARY KEY)"
do_sql "create_parent" "CALL partman.create_parent('t.slw', 'id', 'id', '10', 1)"
q "UPDATE partman.part_config SET premake = 3 WHERE table_name = 'slw'"

# a run for all schemas skips at once while the lock is held
q "SELECT GET_LOCK('partman.maintenance', 10); DO SLEEP(5); SELECT RELEASE_LOCK('partman.maintenance');" >/dev/null 2>&1 &
holder=$!
held_lock
eq "another session holds the lock" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "0"
do_sql "run_maintenance while the lock is held" "CALL partman.run_maintenance()"
eq "run for all schemas skips" "$(skips)" "1"
wait "$holder"

# a run for one schema waits for the lock, then runs
q "SELECT GET_LOCK('partman.maintenance', 10); DO SLEEP(5); SELECT RELEASE_LOCK('partman.maintenance');" >/dev/null 2>&1 &
holder=$!
held_lock
eq "the lock is held again" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "0"
do_sql "run_maintenance_schema while the lock is held" "CALL partman.run_maintenance_schema('t')"
wait "$holder"
eq "no new skip row" "$(skips)" "1"
eq "layout applied after the wait" "$(parts t slw)" "p0,p10,p20,p30,pmax"

# schema_lock_wait = 0: a run for one schema skips at once
eq "default schema_lock_wait is 60" "$(q "SELECT value FROM partman.part_settings WHERE name = 'schema_lock_wait'")" "60"
q "UPDATE partman.part_settings SET value = '0' WHERE name = 'schema_lock_wait'"
q "SELECT GET_LOCK('partman.maintenance', 10); DO SLEEP(5); SELECT RELEASE_LOCK('partman.maintenance');" >/dev/null 2>&1 &
holder=$!
held_lock
eq "the lock is held a third time" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "0"
do_sql "run_maintenance_schema with schema_lock_wait 0" "CALL partman.run_maintenance_schema('t')"
eq "the run for one schema skips" "$(skips)" "2"
wait "$holder"

# a huge value is accepted (the wait is capped at 3600 s in _run_maintenance); the lock is free, so the run starts
q "UPDATE partman.part_settings SET value = '999999' WHERE name = 'schema_lock_wait'"
do_sql "run_maintenance_schema with schema_lock_wait 999999" "CALL partman.run_maintenance_schema('t')"
q "UPDATE partman.part_settings SET value = '99999999' WHERE name = 'schema_lock_wait'"
do_sql "run_maintenance_schema with schema_lock_wait 99999999" "CALL partman.run_maintenance_schema('t')"
q "UPDATE partman.part_settings SET value = '60' WHERE name = 'schema_lock_wait'"

# maintenance_wait above 3600 is capped; with one managed table there is no pause between tables at all
q "UPDATE partman.part_settings SET value = '999999' WHERE name = 'maintenance_wait'"
t0=$(date +%s)
do_sql "run_maintenance with maintenance_wait 999999" "CALL partman.run_maintenance()"
elapsed=$(( $(date +%s) - t0 ))
eq "maintenance_wait 999999 returns without waiting" "$([ "$elapsed" -lt 60 ] && echo fast || echo slow)" "fast"
q "UPDATE partman.part_settings SET value = '0' WHERE name = 'maintenance_wait'"
tap_finish
