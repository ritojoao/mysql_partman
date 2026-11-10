#!/usr/bin/env bash
# Upgrade 0.2.0 -> 0.3.0: guards, data kept, same table layout as a fresh install.
# Drops and reinstalls schema partman; leaves a fresh install of the current version.
# Usage: test-upgrade.sh <container>   (PW in the environment)
C="${1:?usage: test-upgrade.sh <container>}"
source "$(dirname "$0")/../lib.sh"

ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
DIST="$ROOT/dist/mysql_partman--$VERSION.sql"
OLD="$ROOT/tests/fixtures/mysql_partman--0.2.0.sql"
UPDATE="$ROOT/updates/mysql_partman--0.2.0--0.3.0.sql"

# has desc text pattern: text must contain pattern (fixed string).
has() {
  if grep -qF -- "$3" <<< "$2"; then pass "$1"; else fail "$1" "have: $2" "want to contain: $3"; fi
}

# layout TABLE: column and index description of partman tables, as a tap table.
snapshot() {
  q "DROP TABLE IF EXISTS tap.$1;
     CREATE TABLE tap.$1 AS
     SELECT 'column' AS kind, TABLE_NAME AS tbl, COLUMN_NAME AS name, ORDINAL_POSITION AS pos,
            COLUMN_TYPE AS a, IS_NULLABLE AS b, COALESCE(COLUMN_DEFAULT, 'NULL') AS c,
            CONCAT_WS('|', EXTRA, COLLATION_NAME, COLUMN_COMMENT) AS d
       FROM information_schema.COLUMNS
      WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME IN ('part_config', 'part_log')
     UNION ALL
     SELECT 'index', TABLE_NAME, INDEX_NAME, SEQ_IN_INDEX, COLUMN_NAME, NON_UNIQUE, '', ''
       FROM information_schema.STATISTICS
      WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME IN ('part_config', 'part_log')"
}

tap_plan 22
q "DROP DATABASE IF EXISTS partman"

# 0.2.0 install and one managed table
out=$(sql < "$OLD" 2>&1) && pass "0.2.0 installs" || fail "0.2.0 installs" "$out"
eq "version 0.2.0" "$(q 'SELECT partman.version()')" "0.2.0"
q "CREATE TABLE t.up (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))"
do_sql "create_parent on 0.2.0" "CALL partman.create_parent('t.up', 'created_at', 'time', 'daily', 3)"
q "UPDATE partman.part_config SET retention = '30 day', retention_keep_table = 1, retention_schema = 't_archive',
          premake = 5, max_partitions_per_run = 50, lock_wait_timeout = 7, lock_retries = 4, lock_retry_sleep = 1
    WHERE table_name = 'up'"
do_sql "maintenance on 0.2.0" "CALL partman.run_maintenance_table('t.up', FALSE)"

COLS="id, table_schema, table_name, control_column, control_type, partition_type, partition_interval, premake,
      retention, retention_keep_table, retention_schema, max_partitions_per_run, lock_wait_timeout,
      lock_retries, lock_retry_sleep, automatic_maintenance, created_at"
before=$(q "SELECT CONCAT_WS('|', $COLS, last_run_at) FROM partman.part_config WHERE table_name = 'up'")
parts_before=$(parts t up)
[[ "$before" == *"|30 day|1|t_archive|"* && -n "${before##*|}" ]] && pass "config row recorded: $before" \
  || fail "config row recorded" "$before"

# the current install file refuses the old layout, and changes nothing
out=$(sql < "$DIST" 2>&1); rc=$?
(( rc != 0 )) && pass "0.3.0 install fails on the old layout" || fail "0.3.0 install fails on the old layout" "$out"
has "install guard message" "$out" "partman: part_config has an older layout; apply updates/mysql_partman--0.2.0--0.3.0.sql first"
eq "failed install left version alone" "$(q 'SELECT partman.version()')" "0.2.0"

# update, then install
out=$(sql < "$UPDATE" 2>&1) && pass "update script applies" || fail "update script applies" "$out"
out=$(sql < "$DIST" 2>&1) && pass "0.3.0 installs after the update" || fail "0.3.0 installs after the update" "$out"
eq "version 0.3.0" "$(q 'SELECT partman.version()')" "0.3.0"

after=$(q "SELECT CONCAT_WS('|', $COLS, maintenance_last_run) FROM partman.part_config WHERE table_name = 'up'")
eq "config row survived unchanged" "$after" "$before"
eq "new columns hold their defaults" "$(q "SELECT CONCAT_WS(',', offset_id, IFNULL(date_trunc_interval, 'NULL'),
     infinite_time_partitions, pmax_repair_max_rows, retention_keep_index, IFNULL(maintenance_order, 'NULL'),
     IFNULL(analyze_new_partition, 'NULL'), long_trx_threshold) FROM partman.part_config WHERE table_name = 'up'")" \
  "0,NULL,1,100000,1,NULL,NULL,60"
eq "default of retention_keep_table is now 1" \
  "$(q "SELECT COLUMN_DEFAULT FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'partman'
         AND TABLE_NAME = 'part_config' AND COLUMN_NAME = 'retention_keep_table'")" "1"

do_sql "run_maintenance after the upgrade" "CALL partman.run_maintenance()"
eq "no errors logged since the upgrade" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error'")" "0"
eq "partitions unchanged by maintenance" "$(parts t up)" "$parts_before"

out=$(sql < "$UPDATE" 2>&1); rc=$?
if (( rc != 0 )); then has "update twice is refused" "$out" "partman: update 0.2.0--0.3.0 already applied"
else fail "update twice is refused" "$out"; fi
eq "refused update changed nothing" "$(q "SELECT COUNT(*) FROM partman.part_config")" "1"

# layout equals a fresh install
snapshot cols_upgraded
q "DROP DATABASE partman"
out=$(sql < "$DIST" 2>&1) && pass "fresh 0.3.0 install" || fail "fresh 0.3.0 install" "$out"
snapshot cols_fresh
eq "columns and indexes recorded" "$(q "SELECT COUNT(*) > 40 FROM tap.cols_fresh")" "1"
eq "upgraded layout equals fresh layout" \
  "$(q "SELECT COUNT(*) FROM ((SELECT * FROM tap.cols_upgraded EXCEPT SELECT * FROM tap.cols_fresh)
                              UNION ALL (SELECT * FROM tap.cols_fresh EXCEPT SELECT * FROM tap.cols_upgraded)) AS diff")" "0"
q "DROP TABLE tap.cols_upgraded; DROP TABLE tap.cols_fresh"
tap_finish
