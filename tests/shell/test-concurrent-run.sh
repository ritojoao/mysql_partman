#!/usr/bin/env bash
# A second maintenance run while another session holds GET_LOCK('partman.maintenance') logs a skip.
# Usage: test-concurrent-run.sh <container>   (PW in the environment)
C="${1:?usage: test-concurrent-run.sh <container>}"
skips() { q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'maintenance' AND status = 'skip'"; }
source "$(dirname "$0")/../lib.sh"

tap_plan 11
q "CREATE TABLE t.conc (id INT NOT NULL PRIMARY KEY)"
do_sql "create_parent" "CALL partman.create_parent('t.conc', 'id', 'id', '10', 1)"
q "UPDATE partman.part_config SET premake = 3 WHERE table_name = 'conc'"

# Session A plays the maintenance run that is already in progress.
q "SELECT GET_LOCK('partman.maintenance', 10); DO SLEEP(8); SELECT RELEASE_LOCK('partman.maintenance');" >/dev/null 2>&1 &
holder=$!
sleep 2
eq "session A holds the lock" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "0"

do_sql "run_maintenance while the lock is held" "CALL partman.run_maintenance()"
eq "skip logged" "$(skips)" "1"
eq "layout unchanged" "$(parts t conc)" "p0,p10,pmax"
do_sql "run_maintenance_table while the lock is held" "CALL partman.run_maintenance_table('t.conc', NULL, FALSE)"
eq "layout still unchanged" "$(parts t conc)" "p0,p10,pmax"
eq "second skip logged" "$(skips)" "2"

wait "$holder"
do_sql "run_maintenance after the lock is gone" "CALL partman.run_maintenance()"
eq "layout applied" "$(parts t conc)" "p0,p10,p20,p30,pmax"
eq "no skip once the lock is free" "$(skips)" "2"
tap_finish
