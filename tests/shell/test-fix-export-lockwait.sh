#!/usr/bin/env bash
# export_pending reads schema_lock_wait like run_maintenance: a value of 5 digits or more is capped at 3600 seconds, it
# does not fall back to 60.
# Usage: test-fix-export-lockwait.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-export-lockwait.sh <container>}"
source "$(dirname "$0")/../lib.sh"

tap_plan 2
q "UPDATE partman.part_settings SET value = '99999999' WHERE name = 'schema_lock_wait'"
q "SELECT GET_LOCK('partman.maintenance', 10); DO SLEEP(68); SELECT RELEASE_LOCK('partman.maintenance');" >/dev/null 2>&1 &
holder=$!
for _ in $(seq 100); do [ "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" = 0 ] && break; sleep 0.1; done
eq "another session holds the lock" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "0"
do_sql "export_pending waits past 60 seconds and gets the lock" "CALL partman.export_pending(NULL)"
wait "$holder" 2>/dev/null

tap_finish
