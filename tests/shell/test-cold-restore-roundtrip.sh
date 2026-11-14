#!/usr/bin/env bash
# restore_partition, the round trip: export_partition (file:///, csv and text) -> the partition leaves the managed table ->
# restore_partition -> the archive table <table>_<partition> has the count and checksum of the partition, for DATETIME(6),
# DECIMAL, VARCHAR utf8mb4 (accent, 4-byte character, quote, comma, backslash, line breaks, tab, empty string, the text N
# and \N), TEXT and NULL. Also: replace (kept until verified), row count mismatch, missing file, restore_schema, allow_live.
# MariaDB loads inside the call. MySQL refuses LOAD DATA inside a routine (errno 1295): the call leaves the empty table
# and returns the statement, this test runs it with the client and calls restore_partition again with verify.
# Usage: test-cold-restore-roundtrip.sh <container>   (PW in the environment)
C="${1:?usage: test-cold-restore-roundtrip.sh <container>}"
source "$(dirname "$0")/../lib.sh"

DIR=$(q "SELECT COALESCE(NULLIF(@@secure_file_priv, ''), '/tmp/')")
[[ "$DIR" == */ ]] || DIR="$DIR/"
PFX="mpmrst_rt$$"
cleanup() {
  if [[ -z "${MPM_HOST:-}" ]]; then docker exec "$C" sh -c "rm -f '${DIR}${PFX}'*" >/dev/null 2>&1; fi
  q "DROP TABLE IF EXISTS t_archive.rt_p20261112" >/dev/null 2>&1
  return 0
}
trap cleanup EXIT

# cs TABLE: count and checksum over every column; strings by their bytes, NULL apart from the empty string
cs() {
  q "SET SESSION group_concat_max_len = 1000000; SELECT CONCAT(COUNT(*), '/', SHA2(GROUP_CONCAT(CONCAT_WS('|', id, created_at, COALESCE(amount, 'null'), HEX(COALESCE(name, '')), ISNULL(name), HEX(COALESCE(body, '')), ISNULL(body), COALESCE(flag, 'null')) ORDER BY id SEPARATOR '#'), 256)) FROM $1" 2>&1
}
# rst PARTITION [OPTIONS_JSON]: restore_partition; when the server answers 'pending' run the statement with the client and
# verify. Sets RST_RC and RST_OUT of the last call, RST_MODE (direct or pending) and RST_LOAD (client load exit code).
rst() {
  local part="$1" opts="${2:-}" st stmt
  [[ -z "$opts" ]] && opts='{}'
  RST_MODE=direct RST_LOAD=0
  RST_OUT=$(q "CALL partman.restore_partition('t.rt', '$part', '$opts')" 2>&1); RST_RC=$?
  st=$(q "SELECT status FROM partman.part_log WHERE action = 'restore' ORDER BY id DESC LIMIT 1")
  if (( RST_RC == 0 )) && [[ "$st" == skip ]]; then
    RST_MODE=pending
    stmt=$(sql --raw -e "SELECT statement FROM partman.part_log WHERE action = 'restore' ORDER BY id DESC LIMIT 1")
    mysql_client -e "$stmt" >/dev/null 2>&1 || RST_LOAD=1
    RST_OUT=$(q "CALL partman.restore_partition('t.rt', '$part', JSON_MERGE_PATCH('$opts', '{\"verify\": true}'))" 2>&1); RST_RC=$?
  fi
}
tab() { q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = '$1' AND TABLE_NAME LIKE '$2'"; }

tap_plan 42
q "TRUNCATE partman.part_export"
sql <<'SQL'
SET timestamp = UNIX_TIMESTAMP('2026-11-10 12:00:00');
CREATE TABLE t.rt (
  id         BIGINT NOT NULL,
  created_at DATETIME(6) NOT NULL,
  amount     DECIMAL(12,4) NULL,
  name       VARCHAR(100) CHARACTER SET utf8mb4 NULL,
  body       TEXT CHARACTER SET utf8mb4 NULL,
  flag       INT NULL,
  PRIMARY KEY (id, created_at),
  KEY ix_flag (flag)
);
CALL partman.create_parent('t.rt', 'created_at', 'time', '1 day', 5);
INSERT INTO t.rt VALUES
  (1, '2026-11-10 08:00:00.123456', 1234.5600,
   CONCAT('Jos', CHAR(195, 169), ', "Maria" ', CHAR(92), ' end'),
   CONCAT('linha1', CHAR(10), 'linha2, "x"', CHAR(9), 'tab', CHAR(13, 10), 'fim'), 7),
  (2, '2026-11-10 09:00:00.999999', -0.0001, NULL, NULL, NULL),
  (3, '2026-11-10 10:00:00', 0, '', CONCAT(CHAR(92), 'N'), 0),
  (4, '2026-11-10 11:00:00.5', 99999999.9999, 'N', 'NULL', NULL),
  (5, '2026-11-10 12:00:00', NULL, CONCAT('smile ', CHAR(240, 159, 152, 128), ' ', CHAR(195, 167), CHAR(195, 163), 'o'), '', 3),
  (6, '2026-11-11 08:00:00.000001', 1.5, CONCAT('a', CHAR(10), CHAR(10), 'b'), NULL, -1),
  (7, '2026-11-11 09:00:00', 2.25, CONCAT(CHAR(92), CHAR(92), CHAR(39), '"', ',', CHAR(9)), 'x', NULL),
  (8, '2026-11-12 08:00:00', 3, 'later', 'later', 1);
SQL
q "UPDATE partman.part_config SET export_target = 'file://${DIR}${PFX}' WHERE table_name = 'rt'"
H10=$(cs "t.rt PARTITION (p20261110)")
H11=$(cs "t.rt PARTITION (p20261111)")
eq "first partition: five rows" "${H10%%/*}" "5"
eq "second partition: two rows" "${H11%%/*}" "2"

# ---- 1. csv --------------------------------------------------------------------------------------------------
do_sql "csv export" "CALL partman.export_partition('t.rt', 'p20261110', NULL)"
eq "csv export verified" "$(q "SELECT status FROM partman.part_export WHERE partition_name = 'p20261110'")" "verified"
q "ALTER TABLE t.rt DROP PARTITION p20261110"
rst p20261110
eq "csv restore succeeds" "$RST_RC" "0"
echo "# csv restore mode: $RST_MODE (client load exit $RST_LOAD)"
eq "csv: count and checksum equal the original, every type" "$(cs t.rt_p20261110)" "$H10"
eq "the archive table is not partitioned" "$(q "SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'rt_p20261110' AND PARTITION_NAME IS NOT NULL")" "0"
eq "same columns and types as the managed table" \
  "$(q "SELECT GROUP_CONCAT(COLUMN_NAME, ' ', COLUMN_TYPE ORDER BY ORDINAL_POSITION) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'rt_p20261110'")" \
  "$(q "SELECT GROUP_CONCAT(COLUMN_NAME, ' ', COLUMN_TYPE ORDER BY ORDINAL_POSITION) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'rt'")"
eq "same indexes" "$(q "SELECT GROUP_CONCAT(DISTINCT INDEX_NAME ORDER BY INDEX_NAME) FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'rt_p20261110'")" "ix_flag,PRIMARY"
eq "part_log: one restore ok row" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'restore' AND status = 'ok'")" "1"
eq "part_log: message names rows and table" "$(q "SELECT message LIKE 'restored 5 rows into t.rt_p20261110 from %' FROM partman.part_log WHERE action = 'restore' AND status = 'ok'")" "1"
eq "the manifest is unchanged" "$(q "SELECT status FROM partman.part_export WHERE partition_name = 'p20261110'")" "verified"
if [[ "$RST_MODE" == pending ]]; then
  eq "pending: one skip row before the ok row" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'restore' AND status = 'skip'")" "1"
else
  skip "pending: one skip row before the ok row" "this server loads inside the call"
fi

# ---- 2. replace ------------------------------------------------------------------------------------------------
rst p20261110
eq "an existing archive table is refused without replace" "$(( RST_RC != 0 )) $(grep -c 'partman: table t.rt_p20261110 already exists: pass replace' <<< "$RST_OUT")" "1 1"
eq "refused: the table is as it was" "$(cs t.rt_p20261110)" "$H10"
q "DELETE FROM t.rt_p20261110 WHERE id <= 2"
rst p20261110 '{"replace": true}'
eq "replace succeeds" "$RST_RC" "0"
eq "replace: the table holds the exported rows again" "$(cs t.rt_p20261110)" "$H10"
eq "replace: no leftover table" "$(tab t 'rt\_p20261110%')" "1"

# ---- 3. text ---------------------------------------------------------------------------------------------------
do_sql "text export" "CALL partman.export_partition('t.rt', 'p20261111', '{\"format\": \"text\"}')"
q "ALTER TABLE t.rt DROP PARTITION p20261111"
rst p20261111
eq "text restore succeeds" "$RST_RC" "0"
eq "text: count and checksum equal the original" "$(cs t.rt_p20261111)" "$H11"

# ---- 4. row count mismatch -------------------------------------------------------------------------------------
q "UPDATE partman.part_export SET rows_exported = rows_exported + 1 WHERE partition_name = 'p20261111'"
rst p20261111 '{"replace": true}'
eq "mismatch with replace: fails with the counts" "$(( RST_RC != 0 )) $(grep -c 'partman: restore row count differs: table 2, manifest 3' <<< "$RST_OUT")" "1 1"
eq "mismatch with replace: the replaced table is back as it was" "$(cs t.rt_p20261111)" "$H11"
eq "mismatch with replace: no leftover table" "$(tab t 'rt\_p20261111%')" "1"
q "DROP TABLE t.rt_p20261110"
q "UPDATE partman.part_export SET rows_exported = rows_exported + 1 WHERE partition_name = 'p20261110'"
rst p20261110
eq "mismatch: fails with the counts" "$(( RST_RC != 0 )) $(grep -c 'partman: restore row count differs: table 5, manifest 6' <<< "$RST_OUT")" "1 1"
eq "mismatch: the new table is gone" "$(tab t 'rt\_p20261110%')" "0"
q "UPDATE partman.part_export SET rows_exported = rows_exported - 1 WHERE partition_name IN ('p20261110', 'p20261111')"

# ---- 5. missing file ---------------------------------------------------------------------------------------------
rst p20261110 "{\"target\": \"file://${DIR}${PFX}_nonexistent\"}"
eq "missing file: the call fails" "$(( RST_RC != 0 ))" "1"
eq "missing file: the failure is reported (inside the call, or by the client load and the count)" \
  "$(( $(grep -c 'partman: restore failed errno' <<< "$RST_OUT") + RST_LOAD + $(grep -c 'restore row count differs: table 0' <<< "$RST_OUT") > 0 ))" "1"
eq "missing file: no table is left" "$(tab t 'rt\_p20261110%')" "0"
eq "missing file: part_log has an error row" "$(q "SELECT COUNT(*) > 0 FROM partman.part_log WHERE action = 'restore' AND status = 'error'")" "1"
rst p20261111 "{\"replace\": true, \"target\": \"file://${DIR}${PFX}_nonexistent\"}"
eq "missing file with replace: the call fails" "$(( RST_RC != 0 ))" "1"
eq "missing file with replace: the old table is back as it was" "$(cs t.rt_p20261111)" "$H11"
eq "missing file with replace: no leftover table" "$(tab t 'rt\_p20261111%')" "1"

# ---- 6. restore_schema, allow_live, target option ---------------------------------------------------------------
do_sql "export of a live partition" "CALL partman.export_partition('t.rt', 'p20261112', NULL)"
rst p20261112 ""
eq "a live partition is refused" "$(( RST_RC != 0 )) $(grep -c 'pass allow_live' <<< "$RST_OUT")" "1 1"
rst p20261112 '{"allow_live": true, "restore_schema": "t_archive"}'
eq "allow_live and restore_schema succeed" "$RST_RC" "0"
eq "the table is in restore_schema" "$(q "SELECT COUNT(*) FROM t_archive.rt_p20261112")" "1"
eq "the live partition is untouched" "$(q "SELECT COUNT(*) FROM t.rt PARTITION (p20261112)")" "1"
q "UPDATE partman.part_config SET export_target = NULL WHERE table_name = 'rt'"
q "ALTER TABLE t.rt DROP PARTITION p20261112"
q "DROP TABLE t_archive.rt_p20261112"
rst p20261112 "{\"target\": \"file://${DIR}${PFX}\", \"restore_schema\": \"t_archive\"}"
eq "option target replaces the target of the manifest" "$RST_RC" "0"
eq "target option: the row is back" "$(q "SELECT COUNT(*) FROM t_archive.rt_p20261112")" "1"

# ---- 7. verify without a pending load, the lock ----------------------------------------------------------------------
eq "the lock partman.maintenance is free" "$(q "SELECT GET_LOCK('partman.maintenance', 0)")" "1"
eq "the manifest rows are all still verified" "$(q "SELECT GROUP_CONCAT(DISTINCT status) FROM partman.part_export")" "verified"

tap_finish
