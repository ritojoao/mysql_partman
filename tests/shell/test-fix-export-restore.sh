#!/usr/bin/env bash
# restore_partition safety: a second replace while a restore is pending keeps the saved original (MySQL); a leftover
# <name>_mpmold is never dropped; an archive name of 64 characters survives replace and verify; the warm drop leaves a
# restored table alone; verify refuses a table that no restore created; an archive table made after the verified export
# of the same partition is neither dropped nor replaced; retention refuses a table that waits for its load, and clears the mark of an emptied copy it reuses.
# Usage: test-fix-export-restore.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-export-restore.sh <container>}"
source "$(dirname "$0")/../lib.sh"

DIR=$(q "SELECT COALESCE(NULLIF(@@secure_file_priv, ''), '/tmp/')")
[[ "$DIR" == */ ]] || DIR="$DIR/"
PFX="mpmfix_rst$$"
cleanup() {
  if [[ -z "${MPM_HOST:-}" ]]; then docker exec "$C" sh -c "rm -f '${DIR}${PFX}'*" >/dev/null 2>&1; fi
  return 0
}
trap cleanup EXIT

LONG="l$(printf 'o%.0s' $(seq 1 59))"
count() { q "SELECT COUNT(*) FROM t.$1" 2>/dev/null || echo gone; }
# finish TABLE PART: when the last restore is pending, run its statement with the client and verify
finish() {
  local stmt
  [[ "$(q "SELECT status FROM partman.part_log WHERE action = 'restore' ORDER BY id DESC LIMIT 1")" == skip ]] || return 0
  stmt=$(sql --raw -e "SELECT statement FROM partman.part_log WHERE action = 'restore' ORDER BY id DESC LIMIT 1")
  mysql_client -e "$stmt" && q "CALL partman.restore_partition('t.$1', '$2', '{\"verify\": true}')" >/dev/null
}
# setup TABLE: a managed table with one verified export of p20261110 (two rows)
setup() {
  sql <<SQL
SET timestamp = UNIX_TIMESTAMP('2026-11-10 12:00:00');
CREATE TABLE t.$1 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.$1', 'created_at', 'time', '1 day', 3);
INSERT INTO t.$1 VALUES (1, '2026-11-10 08:00:00', 1), (2, '2026-11-10 09:00:00', 2);
UPDATE partman.part_config SET export_target = 'file://${DIR}${PFX}_$1' WHERE table_name = '$1';
CALL partman.export_partition('t.$1', 'p20261110', NULL);
ALTER TABLE t.$1 DROP PARTITION p20261110;
SQL
}

tap_plan 37
q "TRUNCATE partman.part_export"

# ---- replace twice -----------------------------------------------------------------------------------------------
setup rs >/dev/null
ARCH=rs_p20261110
q "CREATE TABLE t.$ARCH (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id, created_at)); INSERT INTO t.$ARCH VALUES (777, '2026-11-10 08:00:00', 777)"
q "CALL partman.restore_partition('t.rs', 'p20261110', '{\"replace\": true}')" >/dev/null 2>&1
if is_mariadb; then
  skip "second replace of a pending restore is refused" "mariadb: the load runs inside the call"
  skip "the saved original keeps its row" "mariadb: the load runs inside the call"
  q "DROP TABLE t.$ARCH; CREATE TABLE t.$ARCH (id INT); CREATE TABLE t.${ARCH}_mpmold (id INT); INSERT INTO t.${ARCH}_mpmold VALUES (777)"
else
  out=$(q "CALL partman.restore_partition('t.rs', 'p20261110', '{\"replace\": true}')" 2>&1)
  eq "second replace of a pending restore is refused" "$(grep -c "${ARCH}_mpmold exists" <<< "$out" | tr -d ' ')" "1"
  eq "the saved original keeps its row" "$(q "SELECT id FROM t.${ARCH}_mpmold")" "777"
fi
# the state after a crash between RENAME and CREATE: only the saved original is there
q "DROP TABLE t.$ARCH"
out=$(q "CALL partman.restore_partition('t.rs', 'p20261110', NULL)" 2>&1)
eq "a leftover _mpmold without the archive table is refused too" "$(grep -c "${ARCH}_mpmold exists" <<< "$out" | tr -d ' ')" "1"
eq "and kept" "$(count ${ARCH}_mpmold)" "1"
q "DROP TABLE t.${ARCH}_mpmold"

# ---- the warm drop -------------------------------------------------------------------------------------------------
q "CALL partman.restore_partition('t.rs', 'p20261110', NULL)" >/dev/null 2>&1
finish rs p20261110
eq "restored" "$(count $ARCH)" "2"
q "UPDATE t.$ARCH SET v = 999"
q "UPDATE partman.part_export SET finished_at = '2000-01-01'"
q "UPDATE partman.part_config SET export_warm_retention = '1 day' WHERE table_name = 'rs'"
do_sql "warm drop runs" "CALL partman._export_warm_drop((SELECT id FROM partman.part_config WHERE table_name = 'rs'), FALSE, @f)"
eq "the restored table and its edits stay" "$(q "SELECT SUM(v) FROM t.$ARCH" 2>/dev/null)" "1998"

# ---- export_pending between the two restore calls ------------------------------------------------------------------
setup pd >/dev/null
PD=pd_p20261110
manifest() { q "SELECT CONCAT(status, ':', rows_exported, ':', target_uri) FROM partman.part_export WHERE parent_table = '$1'"; }
good=$(manifest pd)
q "CALL partman.restore_partition('t.pd', 'p20261110', NULL)" >/dev/null 2>&1
do_sql "export_pending while the restore may be pending" "CALL partman.export_pending('t.pd')"
eq "the manifest still names the good file" "$(manifest pd)" "$good"
out=$(q "CALL partman.export_partition('t.pd', 'p20261110', '{\"overwrite\": true}')" 2>&1)
eq "export_partition of the restored table is refused" "$(grep -c 'cannot export a restored table' <<< "$out" | tr -d ' ')" "1"
finish pd p20261110
eq "the restore finishes with its rows" "$(count $PD)" "2"
# a saved original next to it is not exported as a partition of its own (the warm drop would take it later)
q "CREATE TABLE t.${PD}_mpmold LIKE t.$PD; ALTER TABLE t.${PD}_mpmold COMMENT = ''"
q "CALL partman.export_pending('t.pd')" >/dev/null
eq "a saved original is not exported" "$(q "SELECT COUNT(*) FROM partman.part_export WHERE parent_table = 'pd'")" "1"
q "DROP TABLE t.${PD}_mpmold"

# ---- archive name of 64 characters --------------------------------------------------------------------------------
setup "$LONG" >/dev/null
q "CALL partman.restore_partition('t.$LONG', 'p20261110', NULL)" >/dev/null 2>&1
finish "$LONG" p20261110
LA=$(q "SELECT TABLE_NAME FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME LIKE 'looo%\\_p20261110'")
eq "the archive name has 64 characters" "${#LA}" "64"
eq "first restore: the table is there with its rows" "$(count "$LA")" "2"
q "DELETE FROM t.$LA WHERE id = 1"
out=$(q "CALL partman.restore_partition('t.$LONG', 'p20261110', '{\"replace\": true}')" 2>&1)
eq "replace runs without an error" "$(grep -c '^ERROR' <<< "$out" | tr -d ' ')" "0"
finish "$LONG" p20261110
eq "replace: the table holds the exported rows" "$(count "$LA")" "2"
eq "replace: no side table is left" "$(q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME LIKE '%mpmold'")" "0"
eq "the restored table is marked in its comment" "$(q "SELECT TABLE_COMMENT FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = '$LA'")" " [partman:restored]"

# ---- retention meets a table of restore_partition ------------------------------------------------------------------
# rt is restored while an expired partition of the same name is back in the managed table
retain() { q "SET timestamp = UNIX_TIMESTAMP('2026-11-20 12:00:00'); CALL partman.run_maintenance_table('t.rt', NULL, NULL)" >/dev/null 2>&1; }
comment() { q "SELECT TABLE_COMMENT FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = '$1'"; }
setup rt >/dev/null
RT=rt_p20261110
q "ALTER TABLE t.rt REORGANIZE PARTITION p20261111 INTO (PARTITION p20261110 VALUES LESS THAN ('2026-11-11'), PARTITION p20261111 VALUES LESS THAN ('2026-11-12'));
   INSERT INTO t.rt VALUES (7, '2026-11-10 10:00:00', 7);
   UPDATE partman.part_config SET retention = '3 days', retention_keep_table = 1, export_target = NULL WHERE table_name = 'rt'"
q "CREATE TABLE t.$RT LIKE t.rt; ALTER TABLE t.$RT REMOVE PARTITIONING; ALTER TABLE t.$RT COMMENT = ' [partman:restored][partman:pending]'"
retain
eq "retention leaves a table that waits for its load alone" "$(count $RT)" "0"
eq "the expired rows stay in the managed table" "$(q "SELECT COUNT(*) FROM t.rt WHERE id = 7")" "1"
eq "and the reason is logged" "$(q "SELECT COUNT(*) > 0 FROM partman.part_log WHERE action = 'retention' AND status = 'error' AND message LIKE '%$RT% waits for a restore%'")" "1"
q "ALTER TABLE t.$RT COMMENT = 'mine [partman:restored]'"
retain
eq "an emptied restored copy is reused" "$(q "SELECT GROUP_CONCAT(id) FROM t.$RT")" "7"
eq "its mark is cleared, the rest of the comment stays" "$(comment $RT)" "mine "
eq "the partition is gone" "$(q "SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'rt' AND PARTITION_NAME = 'p20261110'")" "0"
eq "a finished restore has no pending mark" "$(q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_COMMENT LIKE '%[partman:pending]%'")" "0"

# ---- verify on a table that no restore created ---------------------------------------------------------------------
setup vf >/dev/null
q "CREATE TABLE t.vf_p20261110 LIKE t.vf; ALTER TABLE t.vf_p20261110 REMOVE PARTITIONING;
   INSERT INTO t.vf_p20261110 VALUES (1, '2026-11-10 08:00:00', 1), (2, '2026-11-10 09:00:00', 2), (3, '2026-11-10 10:00:00', 3)"
out=$(q "CALL partman.restore_partition('t.vf', 'p20261110', '{\"verify\": true}')" 2>&1)
eq "verify of an ordinary table is refused" "$(grep -c 'does not wait for a restore' <<< "$out" | tr -d ' ')" "1"
eq "the table and its late row stay" "$(count vf_p20261110)" "3"

# ---- the partition comes back after its archive table was exported and dropped -------------------------------------
UX=ux_p20261110
maintain() { q "SET timestamp = UNIX_TIMESTAMP('$1 12:00:00'); CALL partman.run_maintenance_table('t.ux', NULL, NULL)" >/dev/null 2>&1; }
sql <<SQL >/dev/null
SET timestamp = UNIX_TIMESTAMP('2026-11-10 12:00:00');
CREATE TABLE t.ux (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id, created_at)) COMMENT = 'orders';
CALL partman.create_parent('t.ux', 'created_at', 'time', '1 day', 3);
INSERT INTO t.ux VALUES (1, '2026-11-10 08:00:00', 1);
UPDATE partman.part_config SET retention = '3 days', retention_keep_table = 1, export_target = 'file://${DIR}${PFX}_ux',
       export_warm_retention = '1 hour' WHERE table_name = 'ux';
SQL
maintain 2026-11-20
maintain 2026-11-21
eq "the exported archive table is dropped" "$(count $UX)" "gone"
q "ALTER TABLE t.ux REORGANIZE PARTITION p20261118 INTO (PARTITION p20261110 VALUES LESS THAN ('2026-11-11'), PARTITION p20261118 VALUES LESS THAN ('2026-11-19'));
   INSERT INTO t.ux VALUES (777, '2026-11-10 09:00:00', 7)"
first() { q "SELECT CONCAT(status, ':', rows_exported, ':', target_uri) FROM partman.part_export WHERE parent_table = 'ux' AND partition_name = 'p20261110'"; }
good=$(first)
maintain 2026-11-22
eq "the second archive table holds the new row" "$(q "SELECT GROUP_CONCAT(id) FROM t.$UX")" "777"
eq "it is marked, the comment stays" "$(comment $UX)" "orders [partman:unexported]"
eq "retention logs an alert" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'retention' AND status = 'alert' AND message LIKE 'partition p20261110 was exported before%'")" "1"
maintain 2026-11-24
eq "the warm drop leaves it" "$(q "SELECT GROUP_CONCAT(id) FROM t.$UX")" "777"
eq "and logs why" "$(q "SELECT COUNT(*) > 0 FROM partman.part_log WHERE action = 'export_drop' AND status = 'alert' AND message LIKE '%$UX not dropped: it was archived after%'")" "1"
eq "the manifest still names the first export" "$(first)" "$good"
out=$(q "CALL partman.restore_partition('t.ux', 'p20261110', '{\"replace\": true}')" 2>&1)
eq "a restore does not replace it" "$(grep -c 'cannot replace a table marked' <<< "$out" | tr -d ' ')" "1"
eq "its row is still there" "$(count $UX)" "1"
q "RENAME TABLE t.$UX TO t.ux_late"
q "CALL partman.restore_partition('t.ux', 'p20261110', NULL)" >/dev/null 2>&1
finish ux p20261110
eq "after a rename the first export restores" "$(q "SELECT GROUP_CONCAT(id) FROM t.$UX")" "1"

tap_finish
