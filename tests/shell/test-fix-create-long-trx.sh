#!/usr/bin/env bash
# create_partition_id and partition_gap_fill do not queue their ALTER behind a long transaction that holds a metadata
# lock on the table (every new query would queue behind it). Skipped without the metadata lock instrument.
# Usage: test-fix-create-long-trx.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-create-long-trx.sh <container>}"
source "$(dirname "$0")/../lib.sh"

release() { local id; id=$(q "SELECT ID FROM information_schema.PROCESSLIST WHERE INFO LIKE '%SLEEP(41)%' AND INFO NOT LIKE '%PROCESSLIST%'"); [[ -n "$id" ]] && q "KILL CONNECTION $id" >/dev/null 2>&1; }

ps_on=$(q "SELECT @@performance_schema")
mdl_on=$(q "SELECT COALESCE(MAX(ENABLED), 'NO') FROM performance_schema.setup_instruments WHERE NAME = 'wait/lock/metadata/sql/mdl'" 2>/dev/null)
if [[ "$ps_on" != "1" || "$mdl_on" != "YES" ]]; then
  echo "ok 1 - # SKIP performance_schema or the metadata lock instrument is off"
  echo "1..1"
  exit 0
fi

tap_plan 10
q "CREATE TABLE t.lc (id INT NOT NULL PRIMARY KEY); CREATE TABLE t.lg (id INT NOT NULL PRIMARY KEY)"
do_sql "create_parent lc" "CALL partman.create_parent('t.lc', 'id', 'id', '10', 1)"
do_sql "create_parent lg" "CALL partman.create_parent('t.lg', 'id', 'id', '10', 1)"
q "CALL partman.create_partition_id('t.lg', 35)"
q "ALTER TABLE t.lg REORGANIZE PARTITION p10, p20, p30 INTO (PARTITION p10 VALUES LESS THAN (40))"
q "UPDATE partman.part_config SET long_trx_threshold = 1, lock_wait_timeout = 1, lock_retries = 0 WHERE table_name IN ('lc', 'lg')"

q "BEGIN; SELECT COUNT(*) FROM t.lc; SELECT COUNT(*) FROM t.lg; DO SLEEP(41); COMMIT;" >/dev/null 2>&1 &
holder=$!
trap release EXIT
sleep 3

out=$(q "CALL partman.create_partition_id('t.lc', 45)" 2>&1); rc=$?
if (( rc != 0 )) && grep -q "partman: session [0-9]* holds a metadata lock" <<< "$out"; then pass "create_partition_id refused, naming the session"
else fail "create_partition_id refused, naming the session" "exit $rc" "$out"; fi
# a session time zone away from the server's must not hide the transaction
out=$(q "SET time_zone = '-09:00'; CALL partman.create_partition_id('t.lc', 45)" 2>&1); rc=$?
if (( rc != 0 )) && grep -q "holds a metadata lock" <<< "$out"; then pass "also from another session time zone"
else fail "also from another session time zone" "exit $rc" "$out"; fi
eq "no ALTER was tried" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'lc' AND action = 'create_partition'")" "0"
q "SET @partman_quiet = 1; CALL partman.partition_gap_fill('t.lg', 0)" >/dev/null 2>&1
eq "gap fill left the layout" "$(parts t lg)" "p0,p10,pmax"
eq "gap fill logged the blocker" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'lg' AND action = 'gap_fill' AND status = 'alert' AND message LIKE '%holds a metadata lock%'")" "1"

release
wait "$holder" 2>/dev/null
do_sql "create_partition_id after the transaction ends" "CALL partman.create_partition_id('t.lc', 45)"
do_sql "gap fill after the transaction ends" "SET @partman_quiet = 1; CALL partman.partition_gap_fill('t.lg', 0)"
eq "layouts" "$(parts t lc) $(parts t lg)" "p0,p10,p20,p30,p40,pmax p0,p10,p20,p30,pmax"
tap_finish
