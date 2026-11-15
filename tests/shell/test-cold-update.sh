#!/usr/bin/env bash
# Update 1.0.0 -> 1.1.0 (the cold tier). The 1.0.0 install is the dist file of the tag v1.0.0 (git show), so it also loads on MariaDB.
# Checks: the guard of the new dist refuses an install over the 1.0.0 layout; the update adds export_target, export_format and
# export_warm_retention as trailing columns of part_config and the table part_export; existing rows are kept; the old routines
# still run on the new layout; a second run is refused ("already applied"); an update that stopped before its last step can be
# repeated; the new dist installs twice and the cold tier works on the migrated table.
# Drops and reinstalls schema partman; leaves a fresh install of the current version.
# Usage: test-cold-update.sh <container>   (PW in the environment)
C="${1:?usage: test-cold-update.sh <container>}"
source "$(dirname "$0")/../lib.sh"

ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
DIST="$ROOT/dist/mysql_partman--$VERSION.sql"
UPD="$ROOT/updates/mysql_partman--1.0.0--1.1.0.sql"
OLD="$(mktemp)"
DIR=$(q "SELECT COALESCE(NULLIF(@@secure_file_priv, ''), '/tmp/')")
[[ "$DIR" == */ ]] || DIR="$DIR/"
PFX="mpmcold_upd$$"
cleanup() {
  rm -f "$OLD"
  # leave a fresh install of the current version for the tests that follow
  q "DROP DATABASE IF EXISTS partman" >/dev/null 2>&1
  sql < "$DIST" >/dev/null 2>&1
  if [[ -z "${MPM_HOST:-}" ]]; then docker exec "$C" sh -c "rm -f '${DIR}${PFX}'*" >/dev/null 2>&1; fi
  return 0
}
trap cleanup EXIT

# the 1.0.0 dist: MPM_DIST_100, else git show of the tag (git.exe when the tree is a Windows worktree seen from WSL)
if [[ -n "${MPM_DIST_100:-}" && -f "${MPM_DIST_100}" ]]; then cp "$MPM_DIST_100" "$OLD"
else
  (cd "$ROOT" && git show v1.0.0:dist/mysql_partman--1.0.0.sql) > "$OLD" 2>/dev/null \
    || (cd "$ROOT" && git.exe show v1.0.0:dist/mysql_partman--1.0.0.sql) > "$OLD" 2>/dev/null || : > "$OLD"
fi

tap_plan 44
if ! grep -q 'CREATE PROCEDURE _guard' "$OLD"; then
  for ((i = 1; i <= 44; i++)); do skip "update 1.0.0--1.1.0 check $i" "the dist file of tag v1.0.0 is not available (git show v1.0.0 failed; set MPM_DIST_100)"; done
  tap_finish
  exit 0
fi

COLS="SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY ORDINAL_POSITION) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config'"
NEWCOLS="export_target,export_format,export_warm_retention"
exists() { q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = '$1'"; }
routines() { q "SELECT COALESCE(GROUP_CONCAT(ROUTINE_NAME ORDER BY ROUTINE_NAME), '') FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = 'partman' AND ROUTINE_NAME IN ('export_partition', 'export_pending', 'record_export')"; }

# ---- the 1.0.0 install --------------------------------------------------------------------------------------
q "SET GLOBAL event_scheduler = OFF"
q "DROP DATABASE IF EXISTS partman"
out=$(sql < "$OLD" 2>&1) && pass "the 1.0.0 dist installs" || fail "the 1.0.0 dist installs" "$out"
eq "version 1.0.0" "$(q 'SELECT partman.version()')" "1.0.0"
eq "1.0.0 has no part_export" "$(exists part_export)" "0"
eq "1.0.0 has none of the three columns" "$(q "SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config' AND COLUMN_NAME LIKE 'export%'")" "0"
eq "1.0.0 has none of the new routines" "$(routines)" ""
q "CREATE TABLE t.up (id BIGINT NOT NULL, created_at DATETIME NOT NULL, note VARCHAR(20), PRIMARY KEY (id, created_at))"
do_sql "create_parent with the 1.0.0 routines" "CALL partman.create_parent('t.up', 'created_at', 'time', '1 day', 3)"
q "UPDATE partman.part_config SET retention = '30 day', retention_keep_table = 1, premake = 3 WHERE table_name = 'up'"
COLS_OLD="$(q "$COLS")"
CFG_OLD="$(q "SELECT $COLS_OLD FROM partman.part_config")"
LOGS_OLD="$(q "SELECT COUNT(*) FROM partman.part_log")"

# ---- the new dist over the 1.0.0 layout: the guard refuses --------------------------------------------------------
out=$(sql < "$DIST" 2>&1) && rc=0 || rc=$?
if (( rc != 0 )) && [[ "$out" == *"partman: part_config has an older layout; apply updates/mysql_partman--1.0.0--1.1.0.sql first"* ]]; then
  pass "the new dist is refused on the 1.0.0 layout, with the update named"
else fail "the new dist is refused on the 1.0.0 layout, with the update named" "exit $rc" "$out"; fi
eq "the refused install changed nothing: part_config columns" "$(q "$COLS")" "$COLS_OLD"
eq "the refused install created no new routine" "$(routines)" ""
eq "the refused install created no part_export" "$(exists part_export)" "0"
eq "the refused install kept the config row" "$(q "SELECT $COLS_OLD FROM partman.part_config")" "$CFG_OLD"

# ---- the update ---------------------------------------------------------------------------------------------
out=$(sql < "$UPD" 2>&1) && rc=0 || rc=$?
eq "the update applies" "$rc:$out" "0:"
eq "part_config: the old columns, then the three new ones last, in this order" "$(q "$COLS")" "$COLS_OLD,$NEWCOLS"
eq "part_config: export_target VARCHAR(512) NULL" \
  "$(q "SELECT CONCAT(COLUMN_TYPE, ' ', IS_NULLABLE) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config' AND COLUMN_NAME = 'export_target'")" "varchar(512) YES"
eq "part_config: export_format VARCHAR(8) NOT NULL" \
  "$(q "SELECT CONCAT(COLUMN_TYPE, ' ', IS_NULLABLE) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config' AND COLUMN_NAME = 'export_format'")" "varchar(8) NO"
eq "part_config: export_warm_retention VARCHAR(32) NULL" \
  "$(q "SELECT CONCAT(COLUMN_TYPE, ' ', IS_NULLABLE) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_config' AND COLUMN_NAME = 'export_warm_retention'")" "varchar(32) YES"
eq "the existing row kept its values" "$(q "SELECT $COLS_OLD FROM partman.part_config")" "$CFG_OLD"
eq "the existing row: export_format csv, the other two NULL" \
  "$(q "SELECT CONCAT(export_format, ' ', export_target IS NULL, ' ', export_warm_retention IS NULL) FROM partman.part_config WHERE table_name = 'up'")" "csv 1 1"
eq "part_export exists" "$(exists part_export)" "1"
eq "part_export: columns" "$(q "SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY ORDINAL_POSITION) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_export'")" \
  "id,parent_schema,parent_table,partition_name,archive_schema,archive_table,target_uri,format,rows_table,rows_exported,status,error,started_at,finished_at"
eq "part_export: unique key on table, partition and format" \
  "$(q "SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY SEQ_IN_INDEX) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_export' AND INDEX_NAME = 'uk_export' AND NON_UNIQUE = 0")" \
  "parent_schema,parent_table,partition_name,format"
eq "part_export: status enum" "$(q "SELECT COLUMN_TYPE FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_export' AND COLUMN_NAME = 'status'")" "enum('exported','verified','failed')"
eq "part_export is empty" "$(q "SELECT COUNT(*) FROM partman.part_export")" "0"
eq "part_log.action comment lists export and export_drop" "$(q "SELECT COLUMN_COMMENT LIKE '%export%' AND COLUMN_COMMENT LIKE '%export_drop%' FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'partman' AND TABLE_NAME = 'part_log' AND COLUMN_NAME = 'action'")" "1"
eq "part_log rows unchanged by the update" "$(q "SELECT COUNT(*) FROM partman.part_log")" "$LOGS_OLD"
eq "the update added no routine" "$(routines)" ""
out=$(q "CALL partman.run_maintenance()" 2>&1) && rc=0 || rc=$?
eq "the 1.0.0 routines still run on the new layout" "$rc" "0"
eq "and log no maintenance error" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'maintenance' AND status = 'error'")" "0"
# the run touched maintenance_last_run: take the snapshot of the row again
CFG_OLD="$(q "SELECT $COLS_OLD FROM partman.part_config")"

# ---- the update twice: refused, nothing changed ----------------------------------------------------------------------
out=$(sql < "$UPD" 2>&1) && rc=0 || rc=$?
if (( rc != 0 )) && [[ "$out" == *"partman: update 1.0.0--1.1.0 already applied"* ]]; then pass "a second run of the update is refused"
else fail "a second run of the update is refused" "exit $rc" "$out"; fi
eq "the second run changed no column" "$(q "$COLS")" "$COLS_OLD,$NEWCOLS"
eq "the second run kept the config row" "$(q "SELECT $COLS_OLD FROM partman.part_config")" "$CFG_OLD"

# ---- an update that stopped before its last steps can be repeated -------------------------------------------------------
q "ALTER TABLE partman.part_config DROP COLUMN export_warm_retention"
q "DROP TABLE partman.part_export"
eq "simulated stop: one column and part_export missing" "$(q "$COLS"):$(exists part_export)" "$COLS_OLD,export_target,export_format:0"
out=$(sql < "$UPD" 2>&1) && rc=0 || rc=$?
eq "the update runs again after the stop" "$rc:$out" "0:"
eq "all three columns are back, once, in order" "$(q "$COLS")" "$COLS_OLD,$NEWCOLS"
eq "part_export is back" "$(exists part_export)" "1"
eq "the config row is still intact" "$(q "SELECT $COLS_OLD FROM partman.part_config")" "$CFG_OLD"

# ---- the new dist --------------------------------------------------------------------------------------------------------
out=$(sql < "$DIST" 2>&1) && rc=0 || rc=$?
eq "the new dist installs after the update" "$rc:$out" "0:"
out=$(sql < "$DIST" 2>&1) && rc=0 || rc=$?
eq "and installs a second time" "$rc:$out" "0:"
eq "the new routines are there" "$(routines)" "export_partition,export_pending,record_export"
eq "version is $VERSION" "$(q 'SELECT partman.version()')" "$VERSION"
eq "the config row survived the install" "$(q "SELECT $COLS_OLD FROM partman.part_config")" "$CFG_OLD"

# ---- the cold tier on the migrated table --------------------------------------------------------------------------------
PART="$(q "SELECT DATE_FORMAT(NOW(), 'p%Y%m%d')")"
q "INSERT INTO t.up VALUES (1, NOW(), 'row')"
q "UPDATE partman.part_config SET export_target = 'file://${DIR}${PFX}', export_warm_retention = '1 day' WHERE table_name = 'up'"
out=$(q "CALL partman.export_partition('t.up', '$PART', '{\"dry_run\": true}')" 2>&1) && rc=0 || rc=$?
[[ $rc == 0 && "$out" == *"INTO OUTFILE '${DIR}${PFX}_${PART}.csv'"* ]] && pass "export_partition dry run on the migrated table" || fail "export_partition dry run on the migrated table" "exit $rc" "$out"
out=$(q "CALL partman.export_partition('t.up', '$PART', NULL)" 2>&1) && rc=0 || rc=$?
eq "export_partition runs on the migrated table" "$rc:$(q "SELECT CONCAT(status, ':', rows_table, '/', rows_exported) FROM partman.part_export WHERE partition_name = '$PART'")" "0:verified:1/1"
eq "and wrote the file" "$(q "SELECT LOAD_FILE('${DIR}${PFX}_${PART}.csv') IS NOT NULL")" "1"

tap_finish
