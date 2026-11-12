#!/usr/bin/env bash
# A transaction that read the table and stays open longer than long_trx_threshold makes maintenance
# skip that table (log status skipped, no DDL). After the commit maintenance proceeds. Threshold 0
# turns the check off. Needs performance_schema with the metadata lock instrument; skipped without it.
# Usage: test-long-trx.sh <container>   (PW in the environment)
C="${1:?usage: test-long-trx.sh <container>}"
source "$(dirname "$0")/../lib.sh"

# Ends the holding session now; a long sleep keeps it alive under a loaded host, and a kill keeps the test short.
release() { local id; id=$(q "SELECT ID FROM information_schema.PROCESSLIST WHERE INFO LIKE '%SLEEP($1)%' AND INFO NOT LIKE '%PROCESSLIST%'"); [[ -n "$id" ]] && q "KILL CONNECTION $id" >/dev/null 2>&1; }

skipped() { q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'lt' AND status = 'skipped'"; }

ps_on=$(q "SELECT @@performance_schema")
mdl_on=$(q "SELECT COALESCE(MAX(ENABLED), 'NO') FROM performance_schema.setup_instruments WHERE NAME = 'wait/lock/metadata/sql/mdl'" 2>/dev/null)
if [[ "$ps_on" != "1" || "$mdl_on" != "YES" ]]; then
  echo "ok 1 - # SKIP performance_schema or the metadata lock instrument is off"
  echo "1..1"
  exit 0
fi

tap_plan 17
q "CREATE TABLE t.lt (id INT NOT NULL PRIMARY KEY)"
do_sql "create_parent" "CALL partman.create_parent('t.lt', 'id', 'id', '10', 1)"
q "UPDATE partman.part_config SET premake = 3, long_trx_threshold = 2, lock_wait_timeout = 1, lock_retries = 0
    WHERE table_name = 'lt'"

# Session A: a transaction that read the table and then sits there.
q "BEGIN; SELECT COUNT(*) FROM t.lt; DO SLEEP(40); COMMIT;" >/dev/null 2>&1 &
holder=$!

sleep 1
do_sql "maintenance while the transaction is still young" "CALL partman.run_maintenance_table('t.lt', NULL, TRUE)"
eq "young transaction: not skipped" "$(skipped)" "0"

sleep 2
holder_id=$(q "SELECT ID FROM information_schema.PROCESSLIST WHERE INFO LIKE '%SLEEP(40)%' AND INFO NOT LIKE '%PROCESSLIST%'")
[[ -n "$holder_id" ]] && pass "found the holding session ($holder_id)" || fail "found the holding session"

do_sql "run_maintenance_table with an old transaction" "CALL partman.run_maintenance_table('t.lt', NULL, FALSE)"
eq "table skipped, logged once" "$(skipped)" "1"
eq "layout unchanged" "$(parts t lt)" "p0,p10,pmax"
eq "no error logged" "$(logs lt error)" "0"
msg=$(q "SELECT message FROM partman.part_log WHERE table_name = 'lt' AND status = 'skipped'")
[[ "$msg" == *"session $holder_id holds a metadata lock"* && "$msg" =~ open\ for\ [0-9]+\ s ]] \
  && pass "message names the session and the age" || fail "message names the session and the age" "have: $msg"
eq "maintenance_last_run untouched" "$(q "SELECT maintenance_last_run IS NULL FROM partman.part_config WHERE table_name = 'lt'")" "1"

do_sql "run_maintenance skips it too" "CALL partman.run_maintenance()"
eq "skipped twice" "$(skipped)" "2"

# threshold 0: no check, so the ALTER runs into the metadata lock and fails on lock_wait_timeout
q "UPDATE partman.part_config SET long_trx_threshold = 0 WHERE table_name = 'lt'"
do_sql "run_maintenance_table with the check off" "CALL partman.run_maintenance_table('t.lt', NULL, FALSE)"
eq "not skipped" "$(skipped)" "2"
eq "the ALTER hit the lock instead" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'lt' AND status = 'error' AND message LIKE '%errno 1205%'")" "1"

release 40
wait "$holder" 2>/dev/null
q "UPDATE partman.part_config SET long_trx_threshold = 2 WHERE table_name = 'lt'"
do_sql "maintenance after the commit" "CALL partman.run_maintenance_table('t.lt', NULL, FALSE)"
eq "layout applied" "$(parts t lt)" "p0,p10,p20,p30,pmax"
tap_finish
