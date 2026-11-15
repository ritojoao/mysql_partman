#!/usr/bin/env bash
# Functional upgrade: from every release fixture (0.2.0 to 1.1.0), create managed tables with the API of
# that version, run maintenance, apply the update scripts and the current dist file, then check that the
# managed tables still work (config rows, premake, retention, views, part_log).
# test-upgrade.sh checks the table layouts; this one checks the behaviour.
# Drops and reinstalls schema partman and schema tup; leaves a fresh install of the current version.
# Usage: test-upgrade-functional.sh <container>   (PW in the environment)
#
# Feature matrix assumed per fixture (decided from the fixture source, not at runtime):
#   0.2.0  create_parent only (time, id); updates 23 34 45 56 67 78 89 910
#   0.3.0  adds create_partition (no epoch, no uuid);  updates 34 45 56 67 78 89 910
#   0.4.0  same API as 0.3.0;                           updates 45 56 67 78 89 910
#   0.5.0  adds options epoch and uuid (v7);            updates 56 67 78 89 910
#   0.6.0  same API as 0.5.0;                           updates 67 78 89 910
#   0.7.0  same API as 0.5.0;                           updates 78 89 910
#   0.8.0  same API as 0.5.0;                           updates 89 910
#   0.9.0  same API as 0.5.0;                           updates 910 1011
#
# Assertion plan (T = managed tables, n = update scripts to apply, the dist file not counted):
#   version  T  n  count
#   0.2.0    2  8  29
#   0.3.0    2  7  28
#   0.4.0    2  6  27
#   0.5.0    4  5  36
#   0.6.0    4  4  35
#   0.7.0    4  3  34
#   0.8.0    4  2  33
#   0.9.0    4  1  32
#   fresh install at the end: 1        total 255
# The per version count: fixture 1 + create calls T + pre-upgrade maintenance 1 + n updates + dist 1 +
# version 1 + upgraded maintenance 1 + 3 for the 0.9.0 objects (settings test_hooks and schema_lock_wait,
# throttle_set and throttle_clear, columns time_encoder and time_decoder NULL) + 3 per table (config row,
# interval and premake, partitions view) + newest partition 1 + retention 1 + row counts (T - 1) +
# part_log ok 1 + part_log no errors 1.
#   T=2: 1+2+1+n+1+1+1 + 3 + 6 + 2 + 1 + 2 = 21 + n;  T=4: 1+4+1+n+1+1+1 + 3 + 12 + 2 + 3 + 2 = 31 + n
#   sum 254, +1 = 255
C="${1:?usage: test-upgrade-functional.sh <container>}"
source "$(dirname "$0")/../lib.sh"

ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
DIST="$ROOT/dist/mysql_partman--$VERSION.sql"
FIX2="$ROOT/tests/fixtures/mysql_partman--0.2.0.sql"
FIX3="$ROOT/tests/fixtures/mysql_partman--0.3.0.sql"
FIX4="$ROOT/tests/fixtures/mysql_partman--0.4.0.sql"
FIX5="$ROOT/tests/fixtures/mysql_partman--0.5.0.sql"
FIX6="$ROOT/tests/fixtures/mysql_partman--0.6.0.sql"
FIX7="$ROOT/tests/fixtures/mysql_partman--0.7.0.sql"
FIX8="$ROOT/tests/fixtures/mysql_partman--0.8.0.sql"
FIX9="$ROOT/tests/fixtures/mysql_partman--0.9.0.sql"
FIX10="$ROOT/tests/fixtures/mysql_partman--1.0.0.sql"
FIX11="$ROOT/tests/fixtures/mysql_partman--1.1.0.sql"
UPD23="$ROOT/updates/mysql_partman--0.2.0--0.3.0.sql"
UPD34="$ROOT/updates/mysql_partman--0.3.0--0.4.0.sql"
UPD45="$ROOT/updates/mysql_partman--0.4.0--0.5.0.sql"
UPD56="$ROOT/updates/mysql_partman--0.5.0--0.6.0.sql"
UPD67="$ROOT/updates/mysql_partman--0.6.0--0.7.0.sql"
UPD78="$ROOT/updates/mysql_partman--0.7.0--0.8.0.sql"
UPD89="$ROOT/updates/mysql_partman--0.8.0--0.9.0.sql"
UPD910="$ROOT/updates/mysql_partman--0.9.0--1.0.0.sql"
UPD1011="$ROOT/updates/mysql_partman--1.0.0--1.1.0.sql"
UPD1112="$ROOT/updates/mysql_partman--1.1.0--1.2.0.sql"

T0="SET timestamp = UNIX_TIMESTAMP('2026-11-10 12:00:00');"
T1="SET timestamp = UNIX_TIMESTAMP('2026-11-20 12:00:00');"

# cfg TABLE: interval and premake of a managed table in tup.
cfg() {
  q "SELECT CONCAT_WS('|', partition_interval, premake) FROM partman.part_config
      WHERE table_schema = 'tup' AND table_name = '$1'"
}

# check_table V TABLE ROWS_BEFORE CFG_BEFORE: three assertions that hold for every managed table.
check_table() {
  eq "$1 $2: part_config row survived" "$(q "SELECT COUNT(*) FROM partman.part_config WHERE table_schema = 'tup' AND table_name = '$2'")" "1"
  eq "$1 $2: interval and premake unchanged" "$(cfg "$2")" "$4"
  eq "$1 $2: partitions view answers" "$(q "SELECT COUNT(*) > 0 FROM partman.\`partitions\` WHERE table_schema = 'tup' AND table_name = '$2'")" "1"
}

# rows_same V TABLE ROWS_BEFORE: one assertion, the row count did not change.
rows_same() {
  eq "$1 $2: row count unchanged" "$(q "SELECT COUNT(*) FROM tup.$2")" "$3"
}

# run_version V: fixed case per version, see the matrix at the top.
run_version() {
  local v="$1" fix upds eu=0 out u n_before ok_before ok_after
  local rows_id rows_epoch rows_uuid cfg_time cfg_id cfg_epoch cfg_uuid
  case "$v" in
    0.2.0) fix="$FIX2"; upds=("$UPD23" "$UPD34" "$UPD45" "$UPD56" "$UPD67" "$UPD78" "$UPD89" "$UPD910" "$UPD1011" "$UPD1112") ;;
    0.3.0) fix="$FIX3"; upds=("$UPD34" "$UPD45" "$UPD56" "$UPD67" "$UPD78" "$UPD89" "$UPD910" "$UPD1011" "$UPD1112") ;;
    0.4.0) fix="$FIX4"; upds=("$UPD45" "$UPD56" "$UPD67" "$UPD78" "$UPD89" "$UPD910" "$UPD1011" "$UPD1112") ;;
    0.5.0) fix="$FIX5"; upds=("$UPD56" "$UPD67" "$UPD78" "$UPD89" "$UPD910" "$UPD1011" "$UPD1112"); eu=1 ;;
    0.6.0) fix="$FIX6"; upds=("$UPD67" "$UPD78" "$UPD89" "$UPD910" "$UPD1011" "$UPD1112"); eu=1 ;;
    0.7.0) fix="$FIX7"; upds=("$UPD78" "$UPD89" "$UPD910" "$UPD1011" "$UPD1112"); eu=1 ;;
    0.8.0) fix="$FIX8"; upds=("$UPD89" "$UPD910" "$UPD1011" "$UPD1112"); eu=1 ;;
    0.9.0) fix="$FIX9"; upds=("$UPD910" "$UPD1011" "$UPD1112"); eu=1 ;;
    1.0.0) fix="$FIX10"; upds=("$UPD1011" "$UPD1112"); eu=1 ;;
    1.1.0) fix="$FIX11"; upds=("$UPD1112"); eu=1 ;;
  esac

  q "DROP DATABASE IF EXISTS partman; DROP DATABASE IF EXISTS tup; CREATE DATABASE tup"
  out=$(sql < "$fix" 2>&1) && pass "$v: fixture installs" || fail "$v: fixture installs" "$out"

  q "CREATE TABLE tup.t_time (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
     CREATE TABLE tup.t_id (id INT NOT NULL, v INT NULL, PRIMARY KEY (id))"
  out=$(q "$T0 CALL partman.create_parent('tup.t_time', 'created_at', 'time', '1 day', 4)" 2>&1) \
    && pass "$v: create_parent time table" || fail "$v: create_parent time table" "$out"
  out=$(q "$T0 CALL partman.create_parent('tup.t_id', 'id', 'id', '1000', 4)" 2>&1) \
    && pass "$v: create_parent id table" || fail "$v: create_parent id table" "$out"
  q "UPDATE partman.part_config SET retention = '3 day', retention_keep_table = 0 WHERE table_schema = 'tup' AND table_name = 't_time'"

  if (( eu )); then
    q "CREATE TABLE tup.t_epoch (id BIGINT NOT NULL, ts BIGINT NOT NULL, PRIMARY KEY (id, ts));
       CREATE TABLE tup.t_uuid (id BINARY(16) NOT NULL, PRIMARY KEY (id))"
    out=$(q "$T0 CALL partman.create_partition('tup.t_epoch', 'ts', '1 day', '{\"premake\": 4, \"epoch\": \"seconds\"}')" 2>&1) \
      && pass "$v: create_partition epoch table" || fail "$v: create_partition epoch table" "$out"
    out=$(q "$T0 CALL partman.create_partition('tup.t_uuid', 'id', '1 day', '{\"premake\": 4, \"uuid\": \"v7\"}')" 2>&1) \
      && pass "$v: create_partition uuid table" || fail "$v: create_partition uuid table" "$out"
  fi

  q "$T0 INSERT INTO tup.t_time (created_at) VALUES ('2026-11-10 12:00:00'), ('2026-11-11 08:00:00'), ('2026-11-12 08:00:00');
      INSERT INTO tup.t_id (id, v) VALUES (1, 1), (1500, 2), (2500, 3), (3999, 4)"
  if (( eu )); then
    q "$T0 INSERT INTO tup.t_epoch (id, ts) VALUES (1, UNIX_TIMESTAMP('2026-11-10 12:00:00')), (2, UNIX_TIMESTAMP('2026-11-12 12:00:00'));
        INSERT INTO tup.t_uuid (id) VALUES
          (UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-10 12:00:00') * 1000), 12, '0'), '70008000000000000000'))),
          (UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-12 12:00:00') * 1000), 12, '0'), '70008000000000000001')))"
  fi
  # 0.2.0 shipped a run_maintenance() that calls run_maintenance_table with three arguments while the procedure
  # takes two (ERROR 1318); the two-argument call is what worked on that release.
  if [[ "$v" == 0.2.0 ]]; then
    do_sql "$v: maintenance before the upgrade" "$T0 CALL partman.run_maintenance_table(NULL, FALSE)"
  else
    do_sql "$v: maintenance before the upgrade" "$T0 CALL partman.run_maintenance()"
  fi

  cfg_time=$(cfg t_time); cfg_id=$(cfg t_id); cfg_epoch=$(cfg t_epoch); cfg_uuid=$(cfg t_uuid)
  rows_id=$(q "SELECT COUNT(*) FROM tup.t_id")
  rows_epoch=$(q "SELECT COUNT(*) FROM tup.t_epoch" 2>/dev/null); rows_uuid=$(q "SELECT COUNT(*) FROM tup.t_uuid" 2>/dev/null)

  for u in "${upds[@]}"; do
    out=$(sql < "$u" 2>&1) && pass "$v: $(basename "$u") applies" || fail "$v: $(basename "$u") applies" "$out"
  done
  out=$(sql < "$DIST" 2>&1) && pass "$v: $VERSION installs over the upgraded layout" || fail "$v: $VERSION installs over the upgraded layout" "$out"
  eq "$v: version is $VERSION" "$(q 'SELECT partman.version()')" "$VERSION"

  ok_before=$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'ok'")
  do_sql "$v: maintenance after the upgrade, ten days later" "$T1 CALL partman.run_maintenance()"
  ok_after=$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'ok'")

  # The objects of the 0.8.0--0.9.0 update, on every upgraded layout.
  eq "$v: settings test_hooks and schema_lock_wait" "$(q "SELECT GROUP_CONCAT(CONCAT(name, '=', value) ORDER BY name SEPARATOR ',') FROM partman.part_settings WHERE name IN ('test_hooks', 'schema_lock_wait')")" "schema_lock_wait=60,test_hooks=off"
  q "CALL partman.throttle_set('upgrade check', NULL)"
  n_before=$(q "SELECT COUNT(*) FROM partman.part_throttle")
  q "CALL partman.throttle_clear()"
  eq "$v: throttle_set then throttle_clear use part_throttle" "$n_before/$(q "SELECT COUNT(*) FROM partman.part_throttle")" "1/0"
  eq "$v: time_encoder and time_decoder exist and are NULL" "$(q "SELECT CONCAT((SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config' AND COLUMN_NAME IN ('time_encoder', 'time_decoder')), '/', (SELECT COUNT(*) FROM partman.part_config WHERE time_encoder IS NOT NULL OR time_decoder IS NOT NULL))")" "2/0"

  # The objects of the 1.0.0--1.1.0 update (cold tier), on every upgraded layout: the manifest table, the three
  # part_config columns with their defaults on the rows that existed before, and the new routines.
  eq "$v: part_export exists and is empty" "$(q "SELECT CONCAT((SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_export'), '/', (SELECT COUNT(*) FROM partman.part_export))")" "1/0"
  eq "$v: export columns exist and old rows hold the defaults" "$(q "SELECT CONCAT((SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config' AND COLUMN_NAME IN ('export_target', 'export_format', 'export_warm_retention')), '/', (SELECT COUNT(*) FROM partman.part_config WHERE export_target IS NULL AND export_format = 'csv' AND export_warm_retention IS NULL), '/', (SELECT COUNT(*) FROM partman.part_config))")" "3/$(q "SELECT COUNT(*) FROM partman.part_config")/$(q "SELECT COUNT(*) FROM partman.part_config")"
  eq "$v: the 1.1.0 routines exist" "$(q "SELECT GROUP_CONCAT(ROUTINE_NAME ORDER BY ROUTINE_NAME) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = 'partman' AND ROUTINE_NAME IN ('export_partition', 'export_pending', 'record_export', 'convert_verify', 'convert_cutover', 'restore_partition')")" "convert_cutover,convert_verify,export_partition,export_pending,record_export,restore_partition"

  check_table "$v" t_time "" "$cfg_time"
  check_table "$v" t_id "" "$cfg_id"
  eq "$v t_time: newest partition is p20261124" "$(q "SELECT PARTITION_NAME FROM information_schema.PARTITIONS
        WHERE TABLE_SCHEMA = 'tup' AND TABLE_NAME = 't_time' AND PARTITION_NAME <> 'pmax'
        ORDER BY PARTITION_ORDINAL_POSITION DESC LIMIT 1")" "p20261124"
  eq "$v t_time: retention dropped p20261110" "$(q "SELECT COUNT(*) FROM information_schema.PARTITIONS
        WHERE TABLE_SCHEMA = 'tup' AND TABLE_NAME = 't_time' AND PARTITION_NAME = 'p20261110'")" "0"
  rows_same "$v" t_id "$rows_id"
  if (( eu )); then
    check_table "$v" t_epoch "" "$cfg_epoch"
    check_table "$v" t_uuid "" "$cfg_uuid"
    rows_same "$v" t_epoch "$rows_epoch"
    rows_same "$v" t_uuid "$rows_uuid"
  fi
  eq "$v: upgraded maintenance logged ok rows" "$(( ok_after > ok_before ))" "1"
  n_err=$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error'"); (( n_err )) && echo "# error rows: $(q "SELECT CONCAT_WS(' | ', config_id, action, message) FROM partman.part_log WHERE status = 'error' LIMIT 3")" >&2
  eq "$v: no error rows in part_log" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error'")" "0"
}

tap_plan 366

# Released fixtures are MySQL dumps and cannot load on MariaDB: report the whole plan as SKIP.
if is_mariadb; then
  for ((i = 1; i <= 366; i++)); do skip "upgrade check $i" "mariadb: old release fixtures cannot load on MariaDB"; done
  tap_finish
  exit 0
fi

run_version 0.2.0
run_version 0.3.0
run_version 0.4.0
run_version 0.5.0
run_version 0.6.0
run_version 0.7.0
run_version 0.8.0
run_version 0.9.0
run_version 1.0.0
run_version 1.1.0

q "DROP DATABASE IF EXISTS tup; DROP DATABASE IF EXISTS partman"
out=$(sql < "$DIST" 2>&1) && pass "leaves a fresh $VERSION install" || fail "leaves a fresh $VERSION install" "$out"
tap_finish
