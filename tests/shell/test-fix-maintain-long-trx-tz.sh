#!/usr/bin/env bash
# The age of a blocking transaction does not depend on the session time zone: INNODB_TRX.trx_started is in the
# system time zone of the server. Needs performance_schema with the metadata lock instrument; skipped without it.
# Usage: test-fix-maintain-long-trx-tz.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-maintain-long-trx-tz.sh <container>}"
source "$(dirname "$0")/../lib.sh"

# Ends the holding session now, so the test does not wait for its sleep.
release() { local id; id=$(q "SELECT ID FROM information_schema.PROCESSLIST WHERE INFO LIKE '%SLEEP(60)%' AND INFO NOT LIKE '%PROCESSLIST%'"); [[ -n "$id" ]] && q "KILL CONNECTION $id" >/dev/null 2>&1; }
skipped() { q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'ltz' AND status = 'skipped'"; }
# run ZONE DRY: maintenance of t.ltz from a session in that zone; prints the zone the session has afterwards
run() { q "SET time_zone = '$1'; CALL partman.run_maintenance_table('t.ltz', NULL, $2); SELECT @@SESSION.time_zone" | tail -n 1; }

ps_on=$(q "SELECT @@performance_schema")
mdl_on=$(q "SELECT COALESCE(MAX(ENABLED), 'NO') FROM performance_schema.setup_instruments WHERE NAME = 'wait/lock/metadata/sql/mdl'" 2>/dev/null)
if [[ "$ps_on" != "1" || "$mdl_on" != "YES" ]]; then
  echo "ok 1 - # SKIP performance_schema or the metadata lock instrument is off"
  echo "1..1"
  exit 0
fi

tap_plan 7
q "CREATE TABLE t.ltz (id INT NOT NULL PRIMARY KEY)"
do_sql "create_parent" "CALL partman.create_parent('t.ltz', 'id', 'id', '10', 1)"
q "UPDATE partman.part_config SET premake = 3, long_trx_threshold = 3600, lock_wait_timeout = 1, lock_retries = 0
    WHERE table_name = 'ltz'"

q "BEGIN; SELECT COUNT(*) FROM t.ltz; DO SLEEP(60); COMMIT;" >/dev/null 2>&1 &
holder=$!
sleep 3

# ahead of the system zone: a young transaction must not look hours old
# (a dry run: the check runs, no ALTER waits for the holder)
eq "session zone restored (+05:00)" "$(run '+05:00' TRUE)" "+05:00"
eq "young transaction, session ahead: not skipped" "$(skipped)" "0"

# behind the system zone: an old transaction must not look young
q "UPDATE partman.part_config SET premake = 5, long_trx_threshold = 2 WHERE table_name = 'ltz'"
eq "session zone restored (-05:00)" "$(run '-05:00' FALSE)" "-05:00"
eq "old transaction, session behind: skipped" "$(skipped)" "1"
age=$(q "SELECT SUBSTRING_INDEX(SUBSTRING_INDEX(message, 'open for ', -1), ' s ', 1) FROM partman.part_log WHERE table_name = 'ltz' AND status = 'skipped'")
[[ "$age" =~ ^[0-9]+$ ]] && (( age < 60 )) && pass "reported age is the real one ($age s)" || fail "reported age is the real one" "have: $age"
eq "no lock error" "$(logs ltz error)" "0"

release
wait "$holder" 2>/dev/null
tap_finish
