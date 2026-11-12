#!/usr/bin/env bash
# drop_partition_*, partition_gap_fill, undo_partition and config_cleanup take GET_LOCK('partman.maintenance') like scheduled maintenance:
# # (and create_partition_*) while another session holds it they wait for lock_wait_timeout and raise an error, changing
# nothing; a dry run takes no lock; the lock is released afterwards, also after a partman_data_<id> refusal.
# Usage: test-manual-lock.sh <container>   (PW in the environment)
C="${1:?usage: test-manual-lock.sh <container>}"
source "$(dirname "$0")/../lib.sh"

# Ends the holding session now; a long sleep keeps the lock under a loaded host, and a kill keeps the test short.
release() { local id; id=$(q "SELECT ID FROM information_schema.PROCESSLIST WHERE INFO LIKE '%SLEEP($1)%' AND INFO NOT LIKE '%PROCESSLIST%'"); [[ -n "$id" ]] && q "KILL CONNECTION $id" >/dev/null 2>&1; }
# wait until the background session really holds the lock (a fixed sleep is too short under load)
held_lock() { for _ in $(seq 100); do [ "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" = 0 ] && return; sleep 0.1; done; }

tap_plan 39
q "CREATE TABLE t.mlk (id INT NOT NULL PRIMARY KEY)"
q "CREATE TABLE t.mgf (id INT NOT NULL PRIMARY KEY)"
do_sql "create_parent mlk" "CALL partman.create_parent('t.mlk', 'id', 'id', '10', 1)"
do_sql "create_parent mgf" "CALL partman.create_parent('t.mgf', 'id', 'id', '10', 1)"
q "UPDATE partman.part_config SET premake = 3, lock_wait_timeout = 1 WHERE table_name IN ('mlk', 'mgf')"
do_sql "run_maintenance" "CALL partman.run_maintenance()"
q "INSERT INTO t.mlk VALUES (35)"
q "ALTER TABLE t.mgf REORGANIZE PARTITION p10, p20 INTO (PARTITION p10 VALUES LESS THAN (30))"
eq "layouts" "$(parts t mlk) $(parts t mgf)" "p0,p10,p20,p30,pmax p0,p10,p30,pmax"

# Session A plays a maintenance run that is in progress.
q "SELECT GET_LOCK('partman.maintenance', 10); DO SLEEP(40); SELECT RELEASE_LOCK('partman.maintenance');" >/dev/null 2>&1 &
holder=$!
held_lock
eq "session A holds the lock" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "0"

out=$(q "CALL partman.drop_partition_id('t.mlk', '10', 0, NULL, FALSE)" 2>&1); rc=$?
if (( rc != 0 )) && grep -q "partman: .*holds the lock" <<< "$out"; then pass "drop_partition_id refused while the lock is held"
else fail "drop_partition_id refused while the lock is held" "exit $rc" "$out"; fi
eq "nothing dropped" "$(parts t mlk)" "p0,p10,p20,p30,pmax"
out=$(q "CALL partman.partition_gap_fill('t.mgf', 0)" 2>&1); rc=$?
if (( rc != 0 )) && grep -q "partman: .*holds the lock" <<< "$out"; then pass "partition_gap_fill refused while the lock is held"
else fail "partition_gap_fill refused while the lock is held" "exit $rc" "$out"; fi
eq "nothing split" "$(parts t mgf)" "p0,p10,p30,pmax"
eq "the refused calls logged no statement" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE action IN ('retention', 'gap_fill')")" "0"
eq "the lock is still session A's" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "0"

# a dry run changes nothing and needs no lock
eq "dry run drop_partition_id while the lock is held" "$(q "SET @partman_quiet = 0; CALL partman.drop_partition_id('t.mlk', '10', 0, NULL, TRUE)" | grep -c 'DROP PARTITION')" "1"
eq "dry run gap fill while the lock is held" "$(q "SET @partman_quiet = 0; CALL partman.partition_gap_fill('t.mgf', 1)" | grep -c 'REORGANIZE PARTITION')" "1"

out=$(q "CALL partman.create_partition_id('t.mlk', 60)" 2>&1); rc=$?
if (( rc != 0 )) && grep -q "partman: .*holds the lock" <<< "$out"; then pass "create_partition_id refused while the lock is held"
else fail "create_partition_id refused while the lock is held" "exit $rc" "$out"; fi
eq "nothing created" "$(parts t mlk)" "p0,p10,p20,p30,pmax"
out=$(q "CALL partman.undo_partition('t.mlk', 0)" 2>&1); rc=$?
if (( rc != 0 )) && grep -q "partman: .*holds the lock" <<< "$out"; then pass "undo_partition refused while the lock is held"
else fail "undo_partition refused while the lock is held" "exit $rc" "$out"; fi
eq "still partitioned and managed after the refused undo" \
   "$(parts t mlk) $(q "SELECT COUNT(*) FROM partman.part_config WHERE table_name = 'mlk'")" "p0,p10,p20,p30,pmax 1"
out=$(q "CALL partman.config_cleanup('t.mgf')" 2>&1); rc=$?
if (( rc != 0 )) && grep -q "partman: .*holds the lock" <<< "$out"; then pass "config_cleanup refused while the lock is held"
else fail "config_cleanup refused while the lock is held" "exit $rc" "$out"; fi
eq "still managed after the refused config_cleanup" "$(q "SELECT COUNT(*) FROM partman.part_config WHERE table_name = 'mgf'")" "1"

release 40
wait "$holder" 2>/dev/null
eq "the lock is free" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "1"

# Session B plays a partition_data_proc / undo_partition_proc run: it holds partman_data_<id>.
mid=$(q "SELECT id FROM partman.part_config WHERE table_name = 'mlk'")
gid=$(q "SELECT id FROM partman.part_config WHERE table_name = 'mgf'")
q "SELECT GET_LOCK('partman_data_$mid', 10), GET_LOCK('partman_data_$gid', 10); DO SLEEP(41); SELECT RELEASE_LOCK('partman_data_$mid'), RELEASE_LOCK('partman_data_$gid');" >/dev/null 2>&1 &
holder=$!
for _ in $(seq 100); do [ "$(q "SELECT IS_FREE_LOCK('partman_data_$mid')")" = 0 ] && break; sleep 0.1; done
out=$(q "CALL partman.undo_partition('t.mlk', 0)" 2>&1); rc=$?
if (( rc != 0 )) && grep -q "partman: .*another partition_data_proc or undo_partition_proc is running" <<< "$out"; then pass "undo_partition refused while partman_data_<id> is held"
else fail "undo_partition refused while partman_data_<id> is held" "exit $rc" "$out"; fi
eq "still partitioned and managed after the data-lock refusal" \
   "$(parts t mlk) $(q "SELECT COUNT(*) FROM partman.part_config WHERE table_name = 'mlk'")" "p0,p10,p20,p30,pmax 1"
eq "the refused undo left partman.maintenance free" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "1"
# the other data-lock refusals must also hand partman.maintenance back
DATA_MSG="partman: .*another partition_data_proc or undo_partition_proc is running"
out=$(q "CALL partman.drop_partition_id('t.mlk', '10', 0, NULL, FALSE)" 2>&1); rc=$?
if (( rc != 0 )) && grep -q "$DATA_MSG" <<< "$out"; then pass "drop_partition_id refused while partman_data_<id> is held"
else fail "drop_partition_id refused while partman_data_<id> is held" "exit $rc" "$out"; fi
eq "nothing dropped after the data-lock refusal" "$(parts t mlk)" "p0,p10,p20,p30,pmax"
eq "the refused drop_partition_id left partman.maintenance free" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "1"
out=$(q "CALL partman.partition_gap_fill('t.mgf', 0)" 2>&1); rc=$?
if (( rc != 0 )) && grep -q "$DATA_MSG" <<< "$out"; then pass "partition_gap_fill refused while partman_data_<id> is held"
else fail "partition_gap_fill refused while partman_data_<id> is held" "exit $rc" "$out"; fi
eq "nothing split after the data-lock refusal" "$(parts t mgf)" "p0,p10,p30,pmax"
eq "the refused partition_gap_fill left partman.maintenance free" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "1"
out=$(q "CALL partman.create_partition_id('t.mlk', 60)" 2>&1); rc=$?
if (( rc != 0 )) && grep -q "$DATA_MSG" <<< "$out"; then pass "create_partition_id refused while partman_data_<id> is held"
else fail "create_partition_id refused while partman_data_<id> is held" "exit $rc" "$out"; fi
eq "nothing created after the data-lock refusal" "$(parts t mlk)" "p0,p10,p20,p30,pmax"
eq "the refused create_partition_id left partman.maintenance free" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "1"
release 41
wait "$holder" 2>/dev/null
# one session: the calls return, and the lock is not left behind
eq "drop_partition_id, then the lock is free in the same session" \
   "$(q "CALL partman.drop_partition_id('t.mlk', '10', 0, NULL, FALSE); SELECT IS_USED_LOCK('partman.maintenance')")" "NULL"
eq "expired partitions dropped" "$(parts t mlk)" "p20,p30,pmax"
eq "partition_gap_fill, then the lock is free in the same session" \
   "$(q "CALL partman.partition_gap_fill('t.mgf', 0); SELECT IS_USED_LOCK('partman.maintenance')")" "NULL"
eq "wide partition split" "$(parts t mgf)" "p0,p10,p20,p30,pmax"
eq "create_partition_id, then the lock is free in the same session" \
   "$(q "CALL partman.create_partition_id('t.mgf', 60); SELECT IS_USED_LOCK('partman.maintenance')")" "NULL"
eq "undo_partition, then the lock is free in the same session" \
   "$(q "CALL partman.undo_partition('t.mlk', 0); SELECT IS_USED_LOCK('partman.maintenance')")" "NULL"
eq "config_cleanup, then the lock is free in the same session" \
   "$(q "CALL partman.config_cleanup('t.mgf'); SELECT IS_USED_LOCK('partman.maintenance')")" "NULL"
tap_finish
