#!/usr/bin/env bash
# export_partition, export_pending and record_export take GET_LOCK('partman.maintenance') like scheduled maintenance: while
# another session holds it they wait (lock_wait_timeout of the table, setting schema_lock_wait) and raise an error, changing
# nothing and writing no file; a dry run of export_partition takes no lock; run_maintenance skips; the lock is released
# afterwards, also after a failed export and after an error.
# Usage: test-cold-lock.sh <container>   (PW in the environment)
C="${1:?usage: test-cold-lock.sh <container>}"
source "$(dirname "$0")/../lib.sh"

# Ends the holding session now; a long sleep keeps the lock under a loaded host, and a kill keeps the test short.
release() { local id; id=$(q "SELECT ID FROM information_schema.PROCESSLIST WHERE INFO LIKE '%SLEEP(41)%' AND INFO NOT LIKE '%PROCESSLIST%'"); [[ -n "$id" ]] && q "KILL CONNECTION $id" >/dev/null 2>&1; return 0; }
# wait until the background session really holds the lock (a fixed sleep is too short under load)
held_lock() { for _ in $(seq 100); do [ "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" = 0 ] && return; sleep 0.1; done; }
free_lock() { for _ in $(seq 100); do [ "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" = 1 ] && return; sleep 0.1; done; }
# refused CALL: exit code not 0 and the message of the lock
refused() {
  local desc="$1" out rc
  out=$(q "$2" 2>&1); rc=$?
  if (( rc != 0 )) && grep -q "partman: a maintenance run or another manual operation holds the lock partman.maintenance" <<< "$out"; then pass "$desc"
  else fail "$desc" "exit $rc" "$out"; fi
}

DIR=$(q "SELECT COALESCE(NULLIF(@@secure_file_priv, ''), '/tmp/')")
[[ "$DIR" == */ ]] || DIR="$DIR/"
PFX="mpmcold_lock$$"
cleanup() {
  release
  if [[ -z "${MPM_HOST:-}" ]]; then docker exec "$C" sh -c "rm -f '${DIR}${PFX}'*" >/dev/null 2>&1; fi
  return 0
}
trap cleanup EXIT

tap_plan 31
q "TRUNCATE partman.part_export"
q "CREATE TABLE t.lk (id BIGINT NOT NULL, created_at DATETIME NOT NULL, note VARCHAR(20), PRIMARY KEY (id, created_at))"
do_sql "create_parent lk" "CALL partman.create_parent('t.lk', 'created_at', 'time', '1 day', 3)"
# two archive tables, named as retention names them (<table>_<partition>); the partition names need not exist
q "CREATE TABLE t.lk_pa LIKE t.lk; ALTER TABLE t.lk_pa REMOVE PARTITIONING; INSERT INTO t.lk_pa VALUES (1, '2026-11-10 08:00:00', 'a'), (2, '2026-11-10 09:00:00', 'b')"
q "CREATE TABLE t.lk_pb LIKE t.lk; ALTER TABLE t.lk_pb REMOVE PARTITIONING; INSERT INTO t.lk_pb VALUES (3, '2026-11-11 08:00:00', 'c')"
q "UPDATE partman.part_config SET lock_wait_timeout = 1, export_target = 'file://${DIR}${PFX}' WHERE table_name = 'lk'"
q "UPDATE partman.part_settings SET value = '1' WHERE name = 'schema_lock_wait'"
eq "no manifest row yet" "$(q "SELECT COUNT(*) FROM partman.part_export")" "0"

# Session A plays a maintenance run that is in progress.
q "SELECT GET_LOCK('partman.maintenance', 10); DO SLEEP(41); SELECT RELEASE_LOCK('partman.maintenance');" >/dev/null 2>&1 &
holder=$!
held_lock
eq "session A holds the lock" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "0"

refused "export_partition refused while the lock is held" "CALL partman.export_partition('t.lk', 'pa', NULL)"
refused "export_pending refused while the lock is held" "CALL partman.export_pending('t.lk')"
refused "export_pending(NULL) refused while the lock is held" "CALL partman.export_pending(NULL)"
refused "record_export refused while the lock is held" "CALL partman.record_export('t.lk', 'pa', '{\"rows\": 2, \"format\": \"parquet\", \"target\": \"s3://b/pa.parquet\"}')"
eq "the refused calls wrote no manifest row" "$(q "SELECT COUNT(*) FROM partman.part_export")" "0"
eq "no file was written" "$(q "SELECT LOAD_FILE('${DIR}${PFX}_pa.csv') IS NULL")" "1"
eq "the refused calls logged no export row" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'export'")" "0"
eq "the lock is still session A's" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "0"

out=$(q "CALL partman.run_maintenance()" 2>&1) && rc=0 || rc=$?
eq "run_maintenance does not fail while the lock is held" "$rc" "0"
eq "run_maintenance logs a skip" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'maintenance' AND status = 'skip'")" "1"
eq "and exports nothing" "$(q "SELECT COUNT(*) FROM partman.part_export")" "0"

# a dry run takes no lock and writes nothing
out=$(q "CALL partman.export_partition('t.lk', 'pa', '{\"dry_run\": true}')" 2>&1) && rc=0 || rc=$?
eq "a dry run works while the lock is held" "$rc" "0"
[[ "$out" == *"INTO OUTFILE '${DIR}${PFX}_pa.csv'"* ]] && pass "and prints the statement" || fail "and prints the statement" "$out"
eq "the dry run left the manifest empty" "$(q "SELECT COUNT(*) FROM partman.part_export")" "0"
eq "the lock is still session A's after the dry run" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "0"

release
wait "$holder" 2>/dev/null
free_lock
eq "the lock is free after session A ends" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "1"

# ---- with the lock free, the calls work and give it back ----------------------------------------------------
out=$(q "CALL partman.export_partition('t.lk', 'pa', NULL)" 2>&1) && rc=0 || rc=$?
eq "export_partition works once the lock is free" "$rc" "0"
eq "pa verified, 2 rows" "$(q "SELECT CONCAT(status, ':', rows_exported) FROM partman.part_export WHERE partition_name = 'pa'")" "verified:2"
eq "the file is there" "$(q "SELECT LOAD_FILE('${DIR}${PFX}_pa.csv') IS NOT NULL")" "1"
eq "export_partition released the lock" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "1"
out=$(q "CALL partman.export_pending('t.lk')" 2>&1) && rc=0 || rc=$?
eq "export_pending works once the lock is free" "$rc" "0"
eq "pb verified, pa untouched" "$(q "SELECT GROUP_CONCAT(CONCAT(partition_name, ':', status) ORDER BY partition_name) FROM partman.part_export")" "pa:verified,pb:verified"
eq "export_pending released the lock" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "1"
out=$(q "CALL partman.record_export('t.lk', 'pa', '{\"rows\": 2, \"format\": \"parquet\", \"target\": \"s3://b/pa.parquet\"}')" 2>&1) && rc=0 || rc=$?
eq "record_export works once the lock is free and released it" "$rc:$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "0:1"

# a failed export and an error in the middle of a call give the lock back too
out=$(q "CALL partman.export_partition('t.lk', 'pa', '{\"overwrite\": true}')" 2>&1) && rc=0 || rc=$?
eq "export over an existing file fails inside the call, not as an error" "$rc:$(q "SELECT status FROM partman.part_export WHERE partition_name = 'pa' AND format = 'csv'")" "0:failed"
eq "the lock is free after a failed export" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "1"
out=$(q "CALL partman.export_partition('t.lk', 'nope', NULL)" 2>&1) && rc=0 || rc=$?
if (( rc != 0 )) && grep -q "partman: no archive table and no partition named nope" <<< "$out"; then pass "an unknown partition is an error"; else fail "an unknown partition is an error" "exit $rc" "$out"; fi
eq "the lock is free after the error" "$(q "SELECT IS_FREE_LOCK('partman.maintenance')")" "1"

tap_finish
