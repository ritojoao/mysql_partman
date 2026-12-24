#!/usr/bin/env bash
# Under READ COMMITTED a copy with delete (the stage drain, and delete_source) must lock the rows of its batch: an
# UPDATE that another session commits between the copy and the delete would otherwise be thrown away with the
# source row. A trigger with SLEEP on the target holds that window open.
# Usage: test-fix-data-lost-update.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-data-lost-update.sh <container>}"
source "$(dirname "$0")/../lib.sh"

tap_plan 9
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# MariaDB before 11.1 knows only tx_isolation
if is_mariadb; then iso=tx_isolation; else iso=transaction_isolation; fi

# drain_and_update NAME CALL FROM TARGET: run CALL under READ COMMITTED and, while its first batch sleeps in the
# trigger of TARGET (the row is copied, not yet deleted), update row 2 of FROM in a second session.
drain_and_update() {
  local name="$1" i
  sql -e "SET SESSION $iso = 'READ-COMMITTED'; $2" > "$work/call" 2>&1 &
  local pid=$!
  for i in $(seq 1 100); do
    [[ "$(q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE STATE = 'User sleep'")" != 0 ]] && break
    sleep 0.1
  done
  # shellcheck disable=SC2034
  matched=$(q "SET SESSION $iso = 'READ-COMMITTED'; UPDATE $3 SET v = 'new' WHERE id = 2; SELECT ROW_COUNT()" 2>&1)
  if wait "$pid"; then pass "$name: the run finished"; else fail "$name: the run finished" "$(<"$work/call")"; fi
}

# 1. the stage drain, phase out: rows leave pmax of the live table
q "CREATE TABLE t.lu (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v VARCHAR(10) NOT NULL, PRIMARY KEY (id, created_at))"
q "CALL partman.create_partition('t.lu', 'created_at', '1 day', '{\"start_partition\": \"2026-11-10\", \"premake\": 1}')" >/dev/null
q "INSERT INTO t.lu VALUES (1, '2027-06-01', 'old'), (2, '2027-06-01', 'old'), (3, '2027-06-01', 'old')"
q "CREATE TABLE t.lu_stage LIKE t.lu"
q "ALTER TABLE t.lu_stage REMOVE PARTITIONING"
# the trigger goes on the staging table, which the run must therefore find: start an unfinished drain by hand
q "UPDATE partman.part_config SET partition_data_in_progress = 1, partition_data_position = JSON_OBJECT('mode', 'pmax',
     'method', 'stage', 'phase', 'out', 'stage', 't.lu_stage', 'key', NULL, 'rows', 0, 'rows_in', 0) WHERE table_name = 'lu'"
q "CREATE TRIGGER t.lu_slow AFTER INSERT ON t.lu_stage FOR EACH ROW SET @x = IF(NEW.id = 3, SLEEP(3), 0)"
drain_and_update stage "CALL partman.partition_data_proc('t.lu', NULL, '{\"method\": \"stage\", \"stage_table\": \"lu_stage\"}')" t.lu
eq "stage: the update waited for the batch and found no row left" "$matched" "0"
eq "stage: no committed update was lost" "$(q "SELECT COUNT(*) FROM t.lu WHERE id = 2 AND v = IF($matched = 1, 'new', 'old')")" "1"
eq "stage: all rows are back" "$(q "SELECT COUNT(*) FROM t.lu")" "3"


eq "stage: the rows went through the staging table" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'lu' AND message LIKE 'done: pmax is empty, 3 rows %'")" "1"
# 2. delete_source
q "CREATE TABLE t.src (id BIGINT NOT NULL PRIMARY KEY, created_at DATETIME NOT NULL, v VARCHAR(10) NOT NULL)"
q "CREATE TABLE t.dst (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v VARCHAR(10) NOT NULL, PRIMARY KEY (id, created_at))"
q "CALL partman.create_partition('t.dst', 'created_at', '1 day', '{\"start_partition\": \"2026-11-10\", \"premake\": 1}')" >/dev/null
q "INSERT INTO t.src VALUES (1, '2026-11-10', 'old'), (2, '2026-11-10', 'old'), (3, '2026-11-10', 'old')"
q "CREATE TRIGGER t.dst_slow AFTER INSERT ON t.dst FOR EACH ROW SET @x = IF(NEW.id = 3, SLEEP(3), 0)"
drain_and_update delete_source "CALL partman.partition_data_proc('t.dst', 't.src', '{\"delete_source\": true}')" t.src
eq "delete_source: the update waited for the batch and found no row left" "$matched" "0"
eq "delete_source: no committed update was lost" "$(q "SELECT COUNT(*) FROM t.dst WHERE id = 2 AND v = IF($matched = 1, 'new', 'old')")" "1"
eq "delete_source: the rows moved" "$(q "SELECT CONCAT((SELECT COUNT(*) FROM t.src), '/', (SELECT COUNT(*) FROM t.dst))")" "0/3"
tap_finish
