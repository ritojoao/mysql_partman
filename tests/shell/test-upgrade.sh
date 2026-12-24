#!/usr/bin/env bash
# Upgrades: 0.2.0 -> 0.3.0 (guard, data kept, layout), 0.3.0 -> 0.4.0 (no table change), 0.4.0 -> 0.5.0
# (partition_method, epoch, has_pmax, time_zone), 0.5.0 -> 0.6.0 (undo and partition_data markers), 0.6.0 -> 0.7.0
# (subpartition and placement columns), 0.7.0 -> 0.8.0 (no table change), 0.8.0 -> 0.9.0 (three column comments, time_encoder and time_decoder, an index and the new tables part_async_queue and part_throttle), and the chain 0.2.0 -> 1.1.0, 0.9.0 -> 1.0.0 (no table change), 1.0.0 -> 1.1.0 (export columns, part_export, a comment).
# The upgraded layout must equal a fresh install of the same version.
# Drops and reinstalls schema partman; leaves a fresh install of the current version.
# Usage: test-upgrade.sh <container>   (PW in the environment)
C="${1:?usage: test-upgrade.sh <container>}"
source "$(dirname "$0")/../lib.sh"

ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
DIST="$ROOT/dist/mysql_partman--$VERSION.sql"
FIX2="$ROOT/tests/fixtures/mysql_partman--0.2.0.sql"
FIX3="$ROOT/tests/fixtures/mysql_partman--0.3.0.sql"
UPD23="$ROOT/updates/mysql_partman--0.2.0--0.3.0.sql"
FIX4="$ROOT/tests/fixtures/mysql_partman--0.4.0.sql"
UPD34="$ROOT/updates/mysql_partman--0.3.0--0.4.0.sql"
UPD45="$ROOT/updates/mysql_partman--0.4.0--0.5.0.sql"
FIX5="$ROOT/tests/fixtures/mysql_partman--0.5.0.sql"
UPD56="$ROOT/updates/mysql_partman--0.5.0--0.6.0.sql"
FIX6="$ROOT/tests/fixtures/mysql_partman--0.6.0.sql"
UPD67="$ROOT/updates/mysql_partman--0.6.0--0.7.0.sql"
FIX7="$ROOT/tests/fixtures/mysql_partman--0.7.0.sql"
UPD78="$ROOT/updates/mysql_partman--0.7.0--0.8.0.sql"
FIX8="$ROOT/tests/fixtures/mysql_partman--0.8.0.sql"
UPD89="$ROOT/updates/mysql_partman--0.8.0--0.9.0.sql"
FIX9="$ROOT/tests/fixtures/mysql_partman--0.9.0.sql"
UPD910="$ROOT/updates/mysql_partman--0.9.0--1.0.0.sql"
FIX10="$ROOT/tests/fixtures/mysql_partman--1.0.0.sql"
UPD1011="$ROOT/updates/mysql_partman--1.0.0--1.1.0.sql"
UPD1112="$ROOT/updates/mysql_partman--1.1.0--1.2.0.sql"
FIX11="$ROOT/tests/fixtures/mysql_partman--1.1.0.sql"
UPD1213="$ROOT/updates/mysql_partman--1.2.0--1.3.0.sql"
FIX12="$ROOT/tests/fixtures/mysql_partman--1.2.0.sql"

# has desc text pattern: text must contain pattern (fixed string).
has() {
  if grep -qF -- "$3" <<< "$2"; then pass "$1"; else fail "$1" "have: $2" "want to contain: $3"; fi
}

# snapshot TABLE: column and index description of partman tables, as a tap table.
snapshot() {
  q "DROP TABLE IF EXISTS tap.$1;
     CREATE TABLE tap.$1 AS
     SELECT 'column' AS kind, TABLE_NAME AS tbl, COLUMN_NAME AS name, ORDINAL_POSITION AS pos,
            COLUMN_TYPE AS a, IS_NULLABLE AS b, COALESCE(COLUMN_DEFAULT, 'NULL') AS c,
            CONCAT_WS('|', EXTRA, COLLATION_NAME, COLUMN_COMMENT) AS d
       FROM information_schema.COLUMNS
      WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME IN ('part_config', 'part_log', 'part_export')
     UNION ALL
     SELECT 'index', TABLE_NAME, INDEX_NAME, SEQ_IN_INDEX, COLUMN_NAME, NON_UNIQUE, '', ''
       FROM information_schema.STATISTICS
      WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME IN ('part_config', 'part_log', 'part_export')"
}

# same_layout desc A B: the two snapshots hold the same rows.
same_layout() {
  eq "$1" "$(q "SELECT COUNT(*) FROM ((SELECT * FROM tap.$2 EXCEPT SELECT * FROM tap.$3)
                UNION ALL (SELECT * FROM tap.$3 EXCEPT SELECT * FROM tap.$2)) AS diff")" "0"
}

COLS="id, table_schema, table_name, control_column, control_type, partition_type, partition_interval, premake,
      retention, retention_keep_table, retention_schema, max_partitions_per_run, lock_wait_timeout,
      lock_retries, lock_retry_sleep, automatic_maintenance, created_at"
ALLCOLS="$COLS, offset_id, IFNULL(date_trunc_interval, 'NULL'), infinite_time_partitions, pmax_repair_max_rows,
      retention_keep_index, IFNULL(maintenance_order, 'NULL'), IFNULL(analyze_new_partition, 'NULL'),
      long_trx_threshold, IFNULL(maintenance_last_run, 'NULL')"

tap_plan 219

# Released fixtures are MySQL dumps and cannot load on MariaDB: report the whole plan as SKIP.
if is_mariadb; then
  for ((i = 1; i <= 219; i++)); do skip "upgrade check $i" "mariadb: old release fixtures cannot load on MariaDB"; done
  tap_finish
  exit 0
fi
q "DROP DATABASE IF EXISTS partman"

# ---- 0.2.0 -> 0.3.0 -> 0.4.0 (the chain) ------------------------------------------------------
out=$(sql < "$FIX2" 2>&1) && pass "0.2.0 installs" || fail "0.2.0 installs" "$out"
eq "version 0.2.0" "$(q 'SELECT partman.version()')" "0.2.0"
q "CREATE TABLE t.up (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))"
do_sql "create_parent on 0.2.0" "CALL partman.create_parent('t.up', 'created_at', 'time', 'daily', 3)"
q "UPDATE partman.part_config SET retention = '30 day', retention_keep_table = 1, retention_schema = 't_archive',
          premake = 5, max_partitions_per_run = 50, lock_wait_timeout = 7, lock_retries = 4, lock_retry_sleep = 1
    WHERE table_name = 'up'"
do_sql "maintenance on 0.2.0" "CALL partman.run_maintenance_table('t.up', FALSE)"

before=$(q "SELECT CONCAT_WS('|', $COLS, last_run_at) FROM partman.part_config WHERE table_name = 'up'")
parts_before=$(parts t up)
[[ "$before" == *"|30 day|1|t_archive|"* && -n "${before##*|}" ]] && pass "config row recorded: $before" \
  || fail "config row recorded" "$before"

# the current install file refuses the old layout, and changes nothing
out=$(sql < "$DIST" 2>&1); rc=$?
(( rc != 0 )) && pass "$VERSION install fails on the 0.2.0 layout" || fail "$VERSION install fails on the 0.2.0 layout" "$out"
has "install guard message" "$out" "partman: part_config has an older layout; apply updates/mysql_partman--0.2.0--0.3.0.sql first"
eq "failed install left version alone" "$(q 'SELECT partman.version()')" "0.2.0"

# 0.2.0 -> 0.3.0
out=$(sql < "$UPD23" 2>&1) && pass "update 0.2.0--0.3.0 applies" || fail "update 0.2.0--0.3.0 applies" "$out"
out=$(sql < "$FIX3" 2>&1) && pass "0.3.0 installs after the update" || fail "0.3.0 installs after the update" "$out"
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

do_sql "run_maintenance on 0.3.0" "CALL partman.run_maintenance()"
eq "no errors logged since the upgrade" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error'")" "0"
eq "partitions unchanged by maintenance" "$(parts t up)" "$parts_before"

out=$(sql < "$UPD23" 2>&1); rc=$?
if (( rc != 0 )); then has "update 0.2.0--0.3.0 twice is refused" "$out" "partman: update 0.2.0--0.3.0 already applied"
else fail "update 0.2.0--0.3.0 twice is refused" "$out"; fi
eq "refused update changed nothing" "$(q "SELECT COUNT(*) FROM partman.part_config")" "1"

snapshot cols_chain_030
eq "0.3.0 layout recorded" "$(q "SELECT COUNT(*) > 40 FROM tap.cols_chain_030")" "1"

# 0.3.0 -> 0.4.0 (the 0.4.0 file comes from tests/fixtures)
cfg030=$(q "SELECT CONCAT_WS('|', $ALLCOLS) FROM partman.part_config WHERE table_name = 'up'")
log030=$(q "SELECT COUNT(*) FROM partman.part_log")
out=$(sql < "$UPD34" 2>&1) && pass "update 0.3.0--0.4.0 applies" || fail "update 0.3.0--0.4.0 applies" "$out"
eq "update 0.3.0--0.4.0 changed no table" "$(q "SELECT COUNT(*) FROM partman.part_log")" "$log030"
out=$(sql < "$FIX4" 2>&1) && pass "0.4.0 installs over 0.3.0" || fail "0.4.0 installs over 0.3.0" "$out"
eq "version 0.4.0" "$(q 'SELECT partman.version()')" "0.4.0"
eq "config row survived unchanged" "$(q "SELECT CONCAT_WS('|', $ALLCOLS) FROM partman.part_config WHERE table_name = 'up'")" "$cfg030"
eq "status view works on 0.4.0" "$(q "SELECT CONCAT(table_name, ' ', partitions) FROM partman.status")" "up 7"
out=$(sql < "$UPD34" 2>&1) && pass "update 0.3.0--0.4.0 twice is harmless" || fail "update 0.3.0--0.4.0 twice is harmless" "$out"
snapshot cols_chain_040
same_layout "0.4.0 layout equals the 0.3.0 layout" cols_chain_030 cols_chain_040

# 0.4.0 -> 0.5.0
out=$(sql < "$FIX5" 2>&1); rc=$?
(( rc != 0 )) && pass "0.5.0 install fails on the 0.4.0 layout" || fail "0.5.0 install fails on the 0.4.0 layout" "$out"
has "install guard message" "$out" "partman: part_config has an older layout; apply updates/mysql_partman--0.4.0--0.5.0.sql first"
eq "failed install left version alone" "$(q 'SELECT partman.version()')" "0.4.0"
do_sql "maintenance on 0.4.0" "CALL partman.run_maintenance()"
cfg040=$(q "SELECT CONCAT_WS('|', $ALLCOLS) FROM partman.part_config WHERE table_name = 'up'")
log040=$(q "SELECT COUNT(*) FROM partman.part_log")
out=$(sql < "$UPD45" 2>&1) && pass "update 0.4.0--0.5.0 applies" || fail "update 0.4.0--0.5.0 applies" "$out"
eq "update 0.4.0--0.5.0 kept the log" "$(q "SELECT COUNT(*) FROM partman.part_log")" "$log040"
out=$(sql < "$FIX5" 2>&1) && pass "0.5.0 installs over 0.4.0 after the update" || fail "0.5.0 installs over 0.4.0 after the update" "$out"
eq "version 0.5.0" "$(q 'SELECT partman.version()')" "0.5.0"
eq "config row survived unchanged" "$(q "SELECT CONCAT_WS('|', $ALLCOLS) FROM partman.part_config WHERE table_name = 'up'")" "$cfg040"
eq "new columns hold their defaults" "$(q "SELECT CONCAT_WS(',', partition_method, epoch, has_pmax, IFNULL(time_zone, 'NULL'))
     FROM partman.part_config WHERE table_name = 'up'")" "range_columns,none,1,NULL"
eq "status view works on the upgraded install" "$(q "SELECT CONCAT(table_name, ' ', partitions) FROM partman.status")" "up 7"
eq "partitions view lists the table" "$(q "SELECT COUNT(*) FROM partman.\`partitions\` WHERE table_name = 'up'")" "7"
do_sql "new procedures run" "SET @partman_quiet = 1; CALL partman.show_partitions('t.up', 'ASC'); CALL partman.check_default(0)"
do_sql "run_maintenance on 0.5.0" "CALL partman.run_maintenance()"
eq "no errors logged on 0.5.0" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error'")" "0"
eq "partitions unchanged by maintenance on 0.5.0" "$(parts t up)" "$parts_before"
out=$(sql < "$UPD45" 2>&1); rc=$?
if (( rc != 0 )); then has "update 0.4.0--0.5.0 twice is refused" "$out" "partman: update 0.4.0--0.5.0 already applied"
else fail "update 0.4.0--0.5.0 twice is refused" "$out"; fi
eq "refused update changed nothing" "$(q "SELECT COUNT(*) FROM partman.part_config")" "1"

snapshot cols_chain_050

# 0.5.0 -> 0.6.0
out=$(sql < "$FIX6" 2>&1); rc=$?
(( rc != 0 )) && pass "0.6.0 install fails on the 0.5.0 layout" || fail "0.6.0 install fails on the 0.5.0 layout" "$out"
has "install guard message" "$out" "partman: part_config has an older layout; apply updates/mysql_partman--0.5.0--0.6.0.sql first"
eq "failed install left version alone" "$(q 'SELECT partman.version()')" "0.5.0"
cfg050=$(q "SELECT CONCAT_WS('|', $ALLCOLS, partition_method, epoch, has_pmax, IFNULL(time_zone, 'NULL')) FROM partman.part_config WHERE table_name = 'up'")
log050=$(q "SELECT COUNT(*) FROM partman.part_log")
out=$(sql < "$UPD56" 2>&1) && pass "update 0.5.0--0.6.0 applies" || fail "update 0.5.0--0.6.0 applies" "$out"
eq "update 0.5.0--0.6.0 kept the log" "$(q "SELECT COUNT(*) FROM partman.part_log")" "$log050"
out=$(sql < "$FIX6" 2>&1) && pass "0.6.0 installs over 0.5.0 after the update" || fail "0.6.0 installs over 0.5.0 after the update" "$out"
eq "version 0.6.0" "$(q 'SELECT partman.version()')" "0.6.0"
eq "config row survived unchanged" "$(q "SELECT CONCAT_WS('|', $ALLCOLS, partition_method, epoch, has_pmax, IFNULL(time_zone, 'NULL')) FROM partman.part_config WHERE table_name = 'up'")" "$cfg050"
eq "new columns hold their defaults" "$(q "SELECT CONCAT_WS(',', undo_in_progress, partition_data_in_progress, IFNULL(partition_data_position, 'NULL'))
     FROM partman.part_config WHERE table_name = 'up'")" "0,0,NULL"
eq "status view works on the upgraded install" "$(q "SELECT CONCAT(table_name, ' ', partitions) FROM partman.status")" "up 7"
do_sql "run_maintenance on 0.6.0" "CALL partman.run_maintenance()"
eq "no errors logged on 0.6.0" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error'")" "0"
eq "partitions unchanged by maintenance on 0.6.0" "$(parts t up)" "$parts_before"
out=$(sql < "$UPD56" 2>&1); rc=$?
if (( rc != 0 )); then has "update 0.5.0--0.6.0 twice is refused" "$out" "partman: update 0.5.0--0.6.0 already applied"
else fail "update 0.5.0--0.6.0 twice is refused" "$out"; fi
eq "refused update changed nothing" "$(q "SELECT COUNT(*) FROM partman.part_config")" "1"
snapshot cols_chain_060

# 0.6.0 -> 0.7.0, still on the chain database (0.2.0 -> ... -> 0.7.0)
parts_before=$(parts t up)
out=$(sql < "$FIX7" 2>&1); rc=$?
(( rc != 0 )) && pass "0.7.0 install fails on the 0.6.0 layout" || fail "0.7.0 install fails on the 0.6.0 layout" "$out"
has "install guard message" "$out" "partman: part_config has an older layout; apply updates/mysql_partman--0.6.0--0.7.0.sql first"
eq "failed install left version alone" "$(q 'SELECT partman.version()')" "0.6.0"
cfg060=$(q "SELECT CONCAT_WS('|', $ALLCOLS, partition_method, epoch, has_pmax, IFNULL(time_zone, 'NULL'), undo_in_progress, partition_data_in_progress) FROM partman.part_config WHERE table_name = 'up'")
log060=$(q "SELECT COUNT(*) FROM partman.part_log")
out=$(sql < "$UPD67" 2>&1) && pass "update 0.6.0--0.7.0 applies" || fail "update 0.6.0--0.7.0 applies" "$out"
eq "update 0.6.0--0.7.0 kept the log" "$(q "SELECT COUNT(*) FROM partman.part_log")" "$log060"
out=$(sql < "$FIX7" 2>&1) && pass "0.7.0 installs over 0.6.0 after the update" || fail "0.7.0 installs over 0.6.0 after the update" "$out"
eq "version 0.7.0" "$(q 'SELECT partman.version()')" "0.7.0"
eq "config row survived unchanged" "$(q "SELECT CONCAT_WS('|', $ALLCOLS, partition_method, epoch, has_pmax, IFNULL(time_zone, 'NULL'), undo_in_progress, partition_data_in_progress) FROM partman.part_config WHERE table_name = 'up'")" "$cfg060"
eq "new columns hold their defaults" "$(q "SELECT CONCAT_WS(',', IFNULL(sub_partition_method, 'NULL'), IFNULL(sub_partition_expr, 'NULL'),
     IFNULL(sub_partitions, 'NULL'), IFNULL(partition_data_directory, 'NULL'))
     FROM partman.part_config WHERE table_name = 'up'")" "NULL,NULL,NULL,NULL"
eq "status view works on the upgraded install" "$(q "SELECT CONCAT(table_name, ' ', partitions, ' ', partitions_left) FROM partman.status")" "up 7 8185"
do_sql "run_maintenance on 0.7.0" "CALL partman.run_maintenance()"
eq "no errors logged on 0.7.0" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error'")" "0"
eq "partitions unchanged by maintenance on 0.7.0" "$(parts t up)" "$parts_before"
q "CREATE TABLE t.upsub (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d))"
do_sql "a sub-partitioned table registers on the upgraded install" "CALL partman.create_partition('t.upsub', 'd', '1 day', '{\"premake\": 2, \"sub_partition_method\": \"hash\", \"sub_partition_expr\": \"id\", \"sub_partitions\": 2}')"
eq "sub-partitioned table has 4 partitions of 2 subpartitions" "$(q "SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'upsub'")" "8"
q "DROP TABLE t.upsub"
q "DELETE FROM partman.part_config WHERE table_name = 'upsub'"
out=$(sql < "$UPD67" 2>&1); rc=$?
if (( rc != 0 )); then has "update 0.6.0--0.7.0 twice is refused" "$out" "partman: update 0.6.0--0.7.0 already applied"
else fail "update 0.6.0--0.7.0 twice is refused" "$out"; fi
eq "refused update changed nothing" "$(q "SELECT COUNT(*) FROM partman.part_config")" "1"
snapshot cols_chain_070

# 0.7.0 -> 0.8.0 (no table change), still on the chain database
cfg070=$(q "SELECT CONCAT_WS('|', $ALLCOLS, partition_method, epoch, has_pmax, IFNULL(time_zone, 'NULL'), undo_in_progress, partition_data_in_progress) FROM partman.part_config WHERE table_name = 'up'")
log070=$(q "SELECT COUNT(*) FROM partman.part_log")
parts_before=$(parts t up)
out=$(sql < "$UPD78" 2>&1) && pass "update 0.7.0--0.8.0 applies" || fail "update 0.7.0--0.8.0 applies" "$out"
eq "update 0.7.0--0.8.0 changed no table" "$(q "SELECT COUNT(*) FROM partman.part_log")" "$log070"
out=$(sql < "$FIX8" 2>&1) && pass "0.8.0 installs over 0.7.0" || fail "0.8.0 installs over 0.7.0" "$out"
eq "version 0.8.0" "$(q 'SELECT partman.version()')" "0.8.0"
eq "config row survived unchanged" "$(q "SELECT CONCAT_WS('|', $ALLCOLS, partition_method, epoch, has_pmax, IFNULL(time_zone, 'NULL'), undo_in_progress, partition_data_in_progress) FROM partman.part_config WHERE table_name = 'up'")" "$cfg070"
eq "status view works on 0.8.0" "$(q "SELECT CONCAT(table_name, ' ', partitions, ' ', partitions_left) FROM partman.status")" "up 7 8185"
do_sql "run_maintenance on 0.8.0" "CALL partman.run_maintenance()"
eq "no errors logged on 0.8.0" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error'")" "0"
eq "partitions unchanged by maintenance on 0.8.0" "$(parts t up)" "$parts_before"
out=$(sql < "$UPD78" 2>&1) && pass "update 0.7.0--0.8.0 twice is harmless" || fail "update 0.7.0--0.8.0 twice is harmless" "$out"
snapshot cols_chain_080
same_layout "0.8.0 layout equals the 0.7.0 layout" cols_chain_070 cols_chain_080

# 0.8.0 -> 0.9.0 (comment of part_log.action, index ix_config_run, new tables part_async_queue and part_throttle), still on the chain database
cfg080=$(q "SELECT CONCAT_WS('|', $ALLCOLS, partition_method, epoch, has_pmax, IFNULL(time_zone, 'NULL'), undo_in_progress, partition_data_in_progress) FROM partman.part_config WHERE table_name = 'up'")
log080=$(q "SELECT COUNT(*) FROM partman.part_log")
parts_before=$(parts t up)
out=$(sql < "$FIX9" 2>&1); rc=$?
if (( rc != 0 )); then has "0.9.0 install is refused on the 0.8.0 layout" "$out" "partman: part_config has an older layout; apply updates/mysql_partman--0.8.0--0.9.0.sql first"
else fail "0.9.0 install is refused on the 0.8.0 layout" "$out"; fi
out=$(sql < "$UPD89" 2>&1) && pass "update 0.8.0--0.9.0 applies" || fail "update 0.8.0--0.9.0 applies" "$out"
eq "update 0.8.0--0.9.0 kept the part_log rows" "$(q "SELECT COUNT(*) FROM partman.part_log")" "$log080"
eq "update 0.8.0--0.9.0 created part_async_queue with 11 columns" "$(q "SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_async_queue'")" "11"
eq "update 0.8.0--0.9.0 created part_throttle with 5 columns" "$(q "SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_throttle'")" "5"
eq "update 0.8.0--0.9.0 created the check constraint ck_part_throttle_id" "$(q "SELECT COUNT(*) FROM information_schema.TABLE_CONSTRAINTS WHERE CONSTRAINT_SCHEMA = 'partman' AND TABLE_NAME = 'part_throttle' AND CONSTRAINT_NAME = 'ck_part_throttle_id' AND CONSTRAINT_TYPE = 'CHECK'")" "1"
eq "update 0.8.0--0.9.0 left: part_async_queue is empty" "$(q "SELECT COUNT(*) FROM partman.part_async_queue")" "0"
eq "update 0.8.0--0.9.0 left: part_throttle is empty, as in a fresh install" "$(q "SELECT COUNT(*) FROM partman.part_throttle")" "0"
eq "update 0.8.0--0.9.0 left: part_settings has test_hooks off, as in a fresh install" "$(q "SELECT COALESCE((SELECT value FROM partman.part_settings WHERE name = 'test_hooks'), 'missing')")" "off"
eq "update 0.8.0--0.9.0 left: part_settings has schema_lock_wait 60, as in a fresh install" "$(q "SELECT COALESCE((SELECT value FROM partman.part_settings WHERE name = 'schema_lock_wait'), 'missing')")" "60"
out=$(sql < "$FIX9" 2>&1) && pass "0.9.0 installs over 0.8.0" || fail "0.9.0 installs over 0.8.0" "$out"
eq "version 0.9.0" "$(q 'SELECT partman.version()')" "0.9.0"
eq "0.9.0 over 0.8.0: part_async_queue is empty" "$(q "SELECT COUNT(*) FROM partman.part_async_queue")" "0"
eq "0.9.0 over 0.8.0: part_throttle is empty, as in a fresh install" "$(q "SELECT COUNT(*) FROM partman.part_throttle")" "0"
eq "0.9.0 over 0.8.0: part_settings has test_hooks off, as in a fresh install" "$(q "SELECT COALESCE((SELECT value FROM partman.part_settings WHERE name = 'test_hooks'), 'missing')")" "off"
eq "0.9.0 over 0.8.0: part_settings has schema_lock_wait 60, as in a fresh install" "$(q "SELECT COALESCE((SELECT value FROM partman.part_settings WHERE name = 'schema_lock_wait'), 'missing')")" "60"
eq "config row survived unchanged" "$(q "SELECT CONCAT_WS('|', $ALLCOLS, partition_method, epoch, has_pmax, IFNULL(time_zone, 'NULL'), undo_in_progress, partition_data_in_progress) FROM partman.part_config WHERE table_name = 'up'")" "$cfg080"
eq "status view works on 0.9.0" "$(q "SELECT CONCAT(table_name, ' ', partitions, ' ', partitions_left) FROM partman.status")" "up 7 8185"
do_sql "run_maintenance on 0.9.0" "CALL partman.run_maintenance()"
eq "no errors logged on 0.9.0" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error'")" "0"
eq "partitions unchanged by maintenance on 0.9.0" "$(parts t up)" "$parts_before"
out=$(sql < "$UPD89" 2>&1); rc=$?
if (( rc != 0 )); then has "update 0.8.0--0.9.0 twice is refused" "$out" "partman: update 0.8.0--0.9.0 already applied"
else fail "update 0.8.0--0.9.0 twice is refused" "$out"; fi
for mode in NO_BACKSLASH_ESCAPES ORACLE; do
  out=$({ echo "SET SESSION sql_mode = CONCAT(@@sql_mode, ',$mode');"; cat "$UPD89"; } | sql 2>&1); rc=$?
  # MySQL itself rejects ORACLE in sql_mode (error 1231), so the SET is the refusal there.
  if (( rc != 0 )) && [ "$mode" = ORACLE ] && ! is_mariadb; then has "update 0.8.0--0.9.0 is refused under sql_mode $mode" "$out" "1231"
  elif (( rc != 0 )); then has "update 0.8.0--0.9.0 is refused under sql_mode $mode" "$out" "partman: install needs a sql_mode without ORACLE and NO_BACKSLASH_ESCAPES"
  else fail "update 0.8.0--0.9.0 is refused under sql_mode $mode" "$out"; fi
done
snapshot cols_chain_090
eq "0.9.0 layout differs from 0.8.0 only in three comments, the columns time_encoder and time_decoder and the index ix_config_run" "$(q "SELECT COUNT(*) FROM ((SELECT * FROM tap.cols_chain_080 EXCEPT SELECT * FROM tap.cols_chain_090)
   UNION ALL (SELECT * FROM tap.cols_chain_090 EXCEPT SELECT * FROM tap.cols_chain_080)) AS d WHERE NOT (tbl = 'part_log' AND name IN ('action', 'ix_config_run')) AND NOT (tbl = 'part_config' AND name IN ('partition_method', 'partition_interval', 'time_encoder', 'time_decoder', 'created_at'))")" "0"
eq "time_encoder and time_decoder sit before created_at" "$(q "SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY ORDINAL_POSITION) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config' AND ORDINAL_POSITION >= (SELECT ORDINAL_POSITION FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config' AND COLUMN_NAME = 'datetime_string')")" "datetime_string,time_encoder,time_decoder,created_at"

# a run that stopped before the last step (the index) can be repeated
settings_rows=$(q "SELECT COUNT(*) FROM partman.part_settings")
q "ALTER TABLE partman.part_log DROP KEY ix_config_run"
out=$(sql < "$FIX9" 2>&1); rc=$?
if (( rc != 0 )); then has "0.9.0 install is refused when ix_config_run is missing" "$out" "partman: part_log has an older layout (index ix_config_run missing); finish updates/mysql_partman--0.8.0--0.9.0.sql"
else fail "0.9.0 install is refused when ix_config_run is missing" "$out"; fi
out=$(sql < "$UPD89" 2>&1) && pass "update 0.8.0--0.9.0 repeats after a stop before the index" || fail "update 0.8.0--0.9.0 repeats after a stop before the index" "$out"
eq "repeated update 0.8.0--0.9.0 created ix_config_run again" "$(q "SELECT COUNT(DISTINCT INDEX_NAME) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_log' AND INDEX_NAME = 'ix_config_run'")" "1"
eq "repeated update 0.8.0--0.9.0 left one time_encoder column" "$(q "SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config' AND COLUMN_NAME = 'time_encoder'")" "1"
eq "repeated update 0.8.0--0.9.0 left one time_decoder column" "$(q "SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config' AND COLUMN_NAME = 'time_decoder'")" "1"
eq "repeated update 0.8.0--0.9.0 did not duplicate part_settings rows" "$(q "SELECT COUNT(*) FROM partman.part_settings")" "$settings_rows"
out=$(sql < "$FIX9" 2>&1) && pass "0.9.0 installs after the repeated update" || fail "0.9.0 installs after the repeated update" "$out"

# 0.9.0 -> 1.0.0 (no table change), still on the chain database
cfg090=$(q "SELECT CONCAT_WS('|', $ALLCOLS, partition_method, epoch, has_pmax, IFNULL(time_zone, 'NULL'), undo_in_progress, partition_data_in_progress) FROM partman.part_config WHERE table_name = 'up'")
log090=$(q "SELECT COUNT(*) FROM partman.part_log")
parts_before=$(parts t up)
out=$(sql < "$UPD910" 2>&1) && pass "update 0.9.0--1.0.0 applies" || fail "update 0.9.0--1.0.0 applies" "$out"
eq "update 0.9.0--1.0.0 changed no table" "$(q "SELECT COUNT(*) FROM partman.part_log")" "$log090"
out=$(sql < "$FIX10" 2>&1) && pass "1.0.0 installs over 0.9.0" || fail "1.0.0 installs over 0.9.0" "$out"
eq "version 1.0.0" "$(q 'SELECT partman.version()')" "1.0.0"
eq "config row survived unchanged over 0.9.0" "$(q "SELECT CONCAT_WS('|', $ALLCOLS, partition_method, epoch, has_pmax, IFNULL(time_zone, 'NULL'), undo_in_progress, partition_data_in_progress) FROM partman.part_config WHERE table_name = 'up'")" "$cfg090"
eq "status view works on 1.0.0 over 0.9.0" "$(q "SELECT CONCAT(table_name, ' ', partitions, ' ', partitions_left) FROM partman.status")" "up 7 8185"
do_sql "run_maintenance on 1.0.0 over 0.9.0" "CALL partman.run_maintenance()"
eq "no errors logged on 1.0.0 over 0.9.0" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error'")" "0"
eq "partitions unchanged by maintenance on 1.0.0 over 0.9.0" "$(parts t up)" "$parts_before"
out=$(sql < "$UPD910" 2>&1) && pass "update 0.9.0--1.0.0 twice is harmless" || fail "update 0.9.0--1.0.0 twice is harmless" "$out"
snapshot cols_chain_100
same_layout "1.0.0 layout equals the 0.9.0 layout" cols_chain_090 cols_chain_100

# 1.0.0 -> 1.1.0 (three part_config columns, the table part_export, a comment of part_log.action), same database
cfg100=$(q "SELECT CONCAT_WS('|', $ALLCOLS, partition_method, epoch, has_pmax, IFNULL(time_zone, 'NULL'), undo_in_progress, partition_data_in_progress) FROM partman.part_config WHERE table_name = 'up'")
log100=$(q "SELECT COUNT(*) FROM partman.part_log")
parts_before=$(parts t up)
out=$(sql < "$FIX11" 2>&1) && rc=0 || rc=$?
if (( rc != 0 )) && [[ "$out" == *"partman: part_config has an older layout; apply updates/mysql_partman--1.0.0--1.1.0.sql first"* ]]; then
  pass "1.1.0 is refused on the 1.0.0 layout, with the update named"
else fail "1.1.0 is refused on the 1.0.0 layout, with the update named" "exit $rc" "$out"; fi
out=$(sql < "$UPD1011" 2>&1) && pass "update 1.0.0--1.1.0 applies" || fail "update 1.0.0--1.1.0 applies" "$out"
eq "update 1.0.0--1.1.0 added part_export, empty" "$(q "SELECT CONCAT((SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_export'), '/', (SELECT COUNT(*) FROM partman.part_export))")" "1/0"
eq "update 1.0.0--1.1.0 added the export columns with their defaults" "$(q "SELECT CONCAT_WS('|', COUNT(*), MIN(IFNULL(export_target, 'NULL')), MIN(export_format), MIN(IFNULL(export_warm_retention, 'NULL'))) FROM partman.part_config WHERE table_name = 'up'")" "1|NULL|csv|NULL"
eq "update 1.0.0--1.1.0 kept the log" "$(q "SELECT COUNT(*) FROM partman.part_log")" "$log100"
out=$(sql < "$FIX11" 2>&1) && pass "1.1.0 installs over 1.0.0" || fail "1.1.0 installs over 1.0.0" "$out"
eq "version 1.1.0" "$(q 'SELECT partman.version()')" "1.1.0"
eq "config row survived unchanged over 1.0.0" "$(q "SELECT CONCAT_WS('|', $ALLCOLS, partition_method, epoch, has_pmax, IFNULL(time_zone, 'NULL'), undo_in_progress, partition_data_in_progress) FROM partman.part_config WHERE table_name = 'up'")" "$cfg100"
eq "the 1.1.0 routines exist over 1.0.0" "$(q "SELECT GROUP_CONCAT(ROUTINE_NAME ORDER BY ROUTINE_NAME) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = 'partman' AND ROUTINE_NAME IN ('export_partition', 'export_pending', 'record_export', 'convert_verify', 'convert_cutover', 'restore_partition')")" "convert_cutover,convert_verify,export_partition,export_pending,record_export,restore_partition"
eq "status view works on 1.1.0 over 1.0.0" "$(q "SELECT CONCAT(table_name, ' ', partitions, ' ', partitions_left) FROM partman.status")" "up 7 8185"
do_sql "run_maintenance on 1.1.0 over 1.0.0" "CALL partman.run_maintenance()"
eq "no errors logged on 1.1.0 over 1.0.0" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error'")" "0"
eq "partitions unchanged by maintenance on 1.1.0 over 1.0.0" "$(parts t up)" "$parts_before"
out=$(sql < "$UPD1011" 2>&1) && rc=0 || rc=$?
if (( rc != 0 )) && [[ "$out" == *"partman: update 1.0.0--1.1.0 already applied"* ]]; then
  pass "update 1.0.0--1.1.0 twice is refused, with the guard message"
else fail "update 1.0.0--1.1.0 twice is refused, with the guard message" "exit $rc" "$out"; fi
snapshot cols_chain_110

# 1.1.0 -> 1.2.0 (no table change: the update is DO 0;), same database
cfg110=$(q "SELECT CONCAT_WS('|', $ALLCOLS, partition_method, epoch, has_pmax, IFNULL(time_zone, 'NULL'), undo_in_progress, partition_data_in_progress) FROM partman.part_config WHERE table_name = 'up'")
log110=$(q "SELECT COUNT(*) FROM partman.part_log")
parts_before=$(parts t up)
out=$(sql < "$UPD1112" 2>&1) && pass "update 1.1.0--1.2.0 applies" || fail "update 1.1.0--1.2.0 applies" "$out"
eq "update 1.1.0--1.2.0 changed no table" "$(q "SELECT COUNT(*) FROM partman.part_log")" "$log110"
out=$(sql < "$FIX12" 2>&1) && pass "1.2.0 installs over 1.1.0" || fail "1.2.0 installs over 1.1.0" "$out"
eq "version 1.2.0" "$(q 'SELECT partman.version()')" "1.2.0"
eq "config row survived unchanged over 1.1.0" "$(q "SELECT CONCAT_WS('|', $ALLCOLS, partition_method, epoch, has_pmax, IFNULL(time_zone, 'NULL'), undo_in_progress, partition_data_in_progress) FROM partman.part_config WHERE table_name = 'up'")" "$cfg110"
eq "status view works on 1.2.0 over 1.1.0" "$(q "SELECT CONCAT(table_name, ' ', partitions, ' ', partitions_left) FROM partman.status")" "up 7 8185"
do_sql "run_maintenance on 1.2.0 over 1.1.0" "CALL partman.run_maintenance()"
eq "no errors logged on 1.2.0 over 1.1.0" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error'")" "0"
eq "partitions unchanged by maintenance on 1.2.0 over 1.1.0" "$(parts t up)" "$parts_before"
out=$(sql < "$UPD1112" 2>&1) && pass "update 1.1.0--1.2.0 twice is harmless" || fail "update 1.1.0--1.2.0 twice is harmless" "$out"
snapshot cols_chain_120
same_layout "1.2.0 layout equals the 1.1.0 layout" cols_chain_110 cols_chain_120

# 1.2.0 -> 1.3.0 (no table change: the update is DO 0;), same database
cfg120=$(q "SELECT CONCAT_WS('|', $ALLCOLS, partition_method, epoch, has_pmax, IFNULL(time_zone, 'NULL'), undo_in_progress, partition_data_in_progress) FROM partman.part_config WHERE table_name = 'up'")
log120=$(q "SELECT COUNT(*) FROM partman.part_log")
parts_before=$(parts t up)
out=$(sql < "$UPD1213" 2>&1) && pass "update 1.2.0--1.3.0 applies" || fail "update 1.2.0--1.3.0 applies" "$out"
eq "update 1.2.0--1.3.0 changed no table" "$(q "SELECT COUNT(*) FROM partman.part_log")" "$log120"
out=$(sql < "$DIST" 2>&1) && pass "$VERSION installs over 1.2.0" || fail "$VERSION installs over 1.2.0" "$out"
eq "version $VERSION" "$(q 'SELECT partman.version()')" "$VERSION"
eq "config row survived unchanged over 1.2.0" "$(q "SELECT CONCAT_WS('|', $ALLCOLS, partition_method, epoch, has_pmax, IFNULL(time_zone, 'NULL'), undo_in_progress, partition_data_in_progress) FROM partman.part_config WHERE table_name = 'up'")" "$cfg120"
eq "status view works on $VERSION over 1.2.0" "$(q "SELECT CONCAT(table_name, ' ', partitions, ' ', partitions_left) FROM partman.status")" "up 7 8185"
do_sql "run_maintenance on $VERSION over 1.2.0" "CALL partman.run_maintenance()"
eq "no errors logged on $VERSION over 1.2.0" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error'")" "0"
eq "partitions unchanged by maintenance on $VERSION over 1.2.0" "$(parts t up)" "$parts_before"
out=$(sql < "$UPD1213" 2>&1) && pass "update 1.2.0--1.3.0 twice is harmless" || fail "update 1.2.0--1.3.0 twice is harmless" "$out"
snapshot cols_chain_130
same_layout "1.3.0 layout equals the 1.2.0 layout" cols_chain_120 cols_chain_130

settings_chain=$(q "SELECT GROUP_CONCAT(CONCAT_WS('|', name, value, description) ORDER BY name SEPARATOR ';') FROM partman.part_settings")
q "DROP DATABASE partman"
out=$(sql < "$FIX5" 2>&1) && pass "fresh 0.5.0 install" || fail "fresh 0.5.0 install" "$out"
snapshot cols_fresh_050
same_layout "chain layout equals fresh 0.5.0 layout" cols_chain_050 cols_fresh_050
q "DROP DATABASE partman"
out=$(sql < "$FIX6" 2>&1) && pass "fresh 0.6.0 install" || fail "fresh 0.6.0 install" "$out"
snapshot cols_fresh_060
same_layout "chain layout equals fresh 0.6.0 layout" cols_chain_060 cols_fresh_060
q "DROP DATABASE partman"
out=$(sql < "$FIX7" 2>&1) && pass "fresh 0.7.0 install" || fail "fresh 0.7.0 install" "$out"
snapshot cols_fresh_070
same_layout "0.6.0 plus update equals the fresh 0.7.0 layout" cols_chain_070 cols_fresh_070
q "DROP DATABASE partman"
out=$(sql < "$FIX8" 2>&1) && pass "fresh 0.8.0 install" || fail "fresh 0.8.0 install" "$out"
snapshot cols_fresh_080
same_layout "0.7.0 plus update equals the fresh 0.8.0 layout" cols_chain_080 cols_fresh_080
q "DROP DATABASE partman"
out=$(sql < "$FIX9" 2>&1) && pass "fresh 0.9.0 install" || fail "fresh 0.9.0 install" "$out"
snapshot cols_fresh_090
same_layout "0.8.0 plus update equals the fresh 0.9.0 layout" cols_chain_090 cols_fresh_090
q "DROP DATABASE partman"
out=$(sql < "$FIX10" 2>&1) && pass "fresh 1.0.0 install" || fail "fresh 1.0.0 install" "$out"
snapshot cols_fresh_100
same_layout "0.9.0 plus update equals the fresh 1.0.0 layout" cols_chain_100 cols_fresh_100
q "DROP DATABASE partman"
out=$(sql < "$FIX11" 2>&1) && pass "fresh 1.1.0 install" || fail "fresh 1.1.0 install" "$out"
snapshot cols_fresh_110
same_layout "1.0.0 plus update equals the fresh 1.1.0 layout" cols_chain_110 cols_fresh_110
q "DROP DATABASE partman"
out=$(sql < "$FIX12" 2>&1) && pass "fresh 1.2.0 install" || fail "fresh 1.2.0 install" "$out"
snapshot cols_fresh_120
same_layout "1.1.0 plus update equals the fresh 1.2.0 layout" cols_chain_120 cols_fresh_120
q "DROP DATABASE partman"
out=$(sql < "$DIST" 2>&1) && pass "fresh $VERSION install" || fail "fresh $VERSION install" "$out"
snapshot cols_fresh_130
same_layout "1.2.0 plus update equals the fresh $VERSION layout" cols_chain_130 cols_fresh_130
eq "part_settings after the upgrade equals a fresh $VERSION install" "$(q "SELECT GROUP_CONCAT(CONCAT_WS('|', name, value, description) ORDER BY name SEPARATOR ';') FROM partman.part_settings")" "$settings_chain"

# ---- 0.3.0 -> 0.4.0 on a fresh 0.3.0 install ------------------------------------------------
q "DROP DATABASE partman"
out=$(sql < "$FIX3" 2>&1) && pass "fresh 0.3.0 install" || fail "fresh 0.3.0 install" "$out"
eq "version 0.3.0 (direct)" "$(q 'SELECT partman.version()')" "0.3.0"
q "CREATE TABLE t.up2 (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id))"
do_sql "create_partition on 0.3.0" "CALL partman.create_partition('t.up2', 'id', '1000', '{\"premake\": 2, \"retention\": \"5000\"}')"
out=$(sql < "$UPD34" 2>&1) && pass "update 0.3.0--0.4.0 applies on a fresh 0.3.0" || fail "update 0.3.0--0.4.0 applies on a fresh 0.3.0" "$out"
out=$(sql < "$FIX4" 2>&1) && pass "0.4.0 installs over a fresh 0.3.0" || fail "0.4.0 installs over a fresh 0.3.0" "$out"
snapshot cols_direct_040
same_layout "direct 0.4.0 layout equals the chain 0.4.0 layout" cols_direct_040 cols_chain_040

# ---- 0.4.0 -> 0.5.0 directly -----------------------------------------------------------------
q "DROP DATABASE partman"
out=$(sql < "$FIX4" 2>&1) && pass "fresh 0.4.0 install" || fail "fresh 0.4.0 install" "$out"
eq "version 0.4.0 (direct)" "$(q 'SELECT partman.version()')" "0.4.0"
do_sql "create_partition on 0.4.0" "CALL partman.create_partition('t.up2', 'id', '1000', '{\"premake\": 2, \"retention\": \"5000\"}')"
cfg=$(q "SELECT CONCAT_WS('|', $ALLCOLS) FROM partman.part_config WHERE table_name = 'up2'")
parts2=$(parts t up2)
out=$(sql < "$UPD45" 2>&1) && pass "update applies on a fresh 0.4.0" || fail "update applies on a fresh 0.4.0" "$out"
out=$(sql < "$FIX5" 2>&1) && pass "0.5.0 installs over a fresh 0.4.0" || fail "0.5.0 installs over a fresh 0.4.0" "$out"
eq "direct upgrade: version 0.5.0" "$(q 'SELECT partman.version()')" "0.5.0"
eq "direct upgrade: config row unchanged" "$(q "SELECT CONCAT_WS('|', $ALLCOLS) FROM partman.part_config WHERE table_name = 'up2'")" "$cfg"
eq "direct upgrade: id table keeps its method" "$(q "SELECT CONCAT_WS(',', partition_method, epoch, has_pmax) FROM partman.part_config WHERE table_name = 'up2'")" "range_columns,none,1"
do_sql "maintenance on the upgraded id table" "CALL partman.run_maintenance()"
eq "direct upgrade: partitions unchanged" "$(parts t up2)" "$parts2"
snapshot cols_direct_050
same_layout "direct upgrade layout equals fresh 0.5.0 layout" cols_direct_050 cols_fresh_050

# ---- 0.5.0 -> 0.6.0 directly -----------------------------------------------------------------
q "DROP DATABASE partman"
out=$(sql < "$FIX5" 2>&1) && pass "fresh 0.5.0 install" || fail "fresh 0.5.0 install" "$out"
eq "version 0.5.0 (direct)" "$(q 'SELECT partman.version()')" "0.5.0"
do_sql "create_partition on 0.5.0" "CALL partman.create_partition('t.up2', 'id', '1000', '{\"premake\": 2, \"retention\": \"5000\"}')"
cfg=$(q "SELECT CONCAT_WS('|', $ALLCOLS) FROM partman.part_config WHERE table_name = 'up2'")
parts2=$(parts t up2)
out=$(sql < "$UPD56" 2>&1) && pass "update applies on a fresh 0.5.0" || fail "update applies on a fresh 0.5.0" "$out"
out=$(sql < "$FIX6" 2>&1) && pass "0.6.0 installs over a fresh 0.5.0" || fail "0.6.0 installs over a fresh 0.5.0" "$out"
eq "direct upgrade: version 0.6.0" "$(q 'SELECT partman.version()')" "0.6.0"
eq "direct upgrade: config row unchanged" "$(q "SELECT CONCAT_WS('|', $ALLCOLS) FROM partman.part_config WHERE table_name = 'up2'")" "$cfg"
do_sql "maintenance on the upgraded table" "CALL partman.run_maintenance()"
eq "direct upgrade: partitions unchanged" "$(parts t up2)" "$parts2"
q "CREATE TABLE t.up2_src (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id)); INSERT INTO t.up2_src VALUES (10, 1), (1500, 2), (2500, 3)"
do_sql "partition_data_proc works on the upgraded table" "CALL partman.partition_data_proc('t.up2', 't.up2_src', '{\"batch_size\": 2}')"
eq "partition_data_proc copied the rows" "$(q "SELECT COUNT(*) FROM t.up2")" "3"
eq "partition_data_proc cleared its marker" "$(q "SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = 'up2'")" "0"
snapshot cols_direct_060
same_layout "direct 0.5.0 upgrade layout equals fresh 0.6.0 layout" cols_direct_060 cols_fresh_060

q "DROP DATABASE partman"
out=$(sql < "$DIST" 2>&1) && pass "leaves a fresh $VERSION install" || fail "leaves a fresh $VERSION install" "$out"
q "DROP TABLE tap.cols_chain_030; DROP TABLE tap.cols_chain_040; DROP TABLE tap.cols_chain_050; DROP TABLE tap.cols_chain_060; DROP TABLE tap.cols_fresh_050; DROP TABLE tap.cols_fresh_060; DROP TABLE tap.cols_direct_040; DROP TABLE tap.cols_direct_050; DROP TABLE tap.cols_direct_060; DROP TABLE tap.cols_chain_070; DROP TABLE tap.cols_fresh_070; DROP TABLE tap.cols_chain_080; DROP TABLE tap.cols_fresh_080; DROP TABLE tap.cols_chain_090; DROP TABLE tap.cols_fresh_090; DROP TABLE tap.cols_chain_100; DROP TABLE tap.cols_fresh_100; DROP TABLE tap.cols_chain_110; DROP TABLE tap.cols_fresh_110; DROP TABLE tap.cols_chain_120; DROP TABLE tap.cols_fresh_120; DROP TABLE tap.cols_chain_130; DROP TABLE tap.cols_fresh_130"
tap_finish
