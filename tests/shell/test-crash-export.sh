#!/usr/bin/env bash
# Server crash (kill -9 of mysqld/mariadbd) in the middle of export_partition to file:/// (SELECT ... INTO OUTFILE of 400000
# rows). The server dies with a partial file on disk and the manifest row at 'exported': it must never read 'verified'.
# Documented behaviour this test pins down: the same call without overwrite is refused (a manifest row exists); with overwrite
# the server still refuses to write over the partial file (INTO OUTFILE never overwrites: status 'failed', not 'verified');
# after the DBA removes the partial file the call with overwrite ends 'verified', and the file equals one written by a
# plain SELECT ... INTO OUTFILE of the same partition (same SHA-256) with the row count of the manifest.
# The test starts a server of its own on its own volume (tests/shell/crash-lib.sh) and removes it on exit.
# Usage: test-crash-export.sh <container of the suite>   (PW in the environment)
SUITE_C="${1:?usage: test-crash-export.sh <container>}"
source "$(dirname "$0")/../lib.sh"
source "$(dirname "$0")/crash-lib.sh"

tap_plan 21
if ! crash_boot "$SUITE_C" export; then fail "own server started and product installed"; tap_finish; exit 0; fi
pass "own server $(q 'SELECT VERSION()') started, product installed"

DIR=$(q "SELECT COALESCE(NULLIF(@@secure_file_priv, ''), '/tmp/')")
[[ "$DIR" == */ ]] || DIR="$DIR/"
PFX="mpmcrash_ex"
PART="p$(q "SELECT DATE_FORMAT(CURDATE() - INTERVAL 1 DAY, '%Y%m%d')")"
FILE="${DIR}${PFX}_${PART}.csv"
REF="${DIR}${PFX}_ref.csv"
START_DAY="$(q "SELECT CURDATE() - INTERVAL 3 DAY")"
fsize() { docker exec "$C" sh -c "stat -c %s '$1' 2>/dev/null || echo -1"; }

q "CREATE TABLE t.ex (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, pad VARCHAR(80) NOT NULL, PRIMARY KEY (id, created_at))"
q "CALL partman.create_partition('t.ex', 'created_at', '1 day', '{\"start_partition\": \"$START_DAY\", \"premake\": 2}')"
q "INSERT INTO t.ex (created_at, v, pad) SELECT CURDATE() - INTERVAL 1 DAY + INTERVAL (n % 86400) SECOND, n, CONCAT('row-', n, '-', REPEAT('x', 50)) FROM $(crash_seq 400000)"
q "UPDATE partman.part_config SET export_target = 'file://${DIR}${PFX}' WHERE table_name = 'ex'"
sumcols() { q "SELECT CONCAT(COUNT(*), '/', SUM(CRC32(CONCAT_WS('|', id, created_at, v, pad)))) FROM t.ex"; }
WANT="$(sumcols)"
eq "setup: 400000 rows, all in the partition $PART" "${WANT%%/*}/$(q "SELECT COUNT(*) FROM t.ex PARTITION ($PART)")" "400000/400000"

# the export of 400000 narrow rows is over in a fraction of a second: take the CPU of the server down to a tenth of a core
# for this one statement so that the kill finds the file half written; the limit is lifted after the restart
docker update --cpu-period 100000 --cpu-quota 10000 "$C" >/dev/null 2>&1
q "CALL partman.export_partition('t.ex', '$PART', NULL)" >/dev/null 2>&1 &
bg=$!
crash_sleep_until '[[ "$(fsize "$FILE")" -gt 0 ]]' 600
seen=$?
crash_kill
wait "$bg" 2>/dev/null
eq "the file had started when the server was killed" "$seen" "0"
docker update --cpu-quota -1 "$C" >/dev/null 2>&1
crash_restart
eq "the server is up again" "$(q "SELECT 1")" "1"
PARTIAL="$(fsize "$FILE")"
echo "# the partial file left by the crash: $PARTIAL bytes"
eq "the file of the crash is still there" "$([[ $PARTIAL -gt 0 ]] && echo yes)" "yes"
st="$(q "SELECT status FROM partman.part_export WHERE partition_name = '$PART'")"
echo "# manifest status after the crash: $st"
eq "the manifest is not verified (the export never reached its UPDATE)" "$([[ -n "$st" && "$st" != verified ]] && echo yes)" "yes"
eq "no verified row at all" "$(q "SELECT COUNT(*) FROM partman.part_export WHERE status = 'verified'")" "0"
eq "the table is intact (count and checksum)" "$(sumcols)" "$WANT"

out=$(q "CALL partman.export_partition('t.ex', '$PART', NULL)" 2>&1)
eq "the same call without overwrite is refused" "$(grep -c 'manifest row exists for .*pass overwrite' <<< "$out" | tr -d ' ')" "1"
eq "the refusal leaves the manifest as it was" "$(q "SELECT status FROM partman.part_export WHERE partition_name = '$PART'")" "$st"
q "CALL partman.export_partition('t.ex', '$PART', '{\"overwrite\": true}')" >/dev/null 2>&1
eq "overwrite over the partial file: the server refuses to write over it, status failed" "$(q "SELECT status FROM partman.part_export WHERE partition_name = '$PART'")" "failed"
eq "the failure says the file exists" "$(q "SELECT LOWER(error) LIKE '%exist%' FROM partman.part_export WHERE partition_name = '$PART'")" "1"
eq "the partial file was not touched by the refused call" "$(fsize "$FILE")" "$PARTIAL"

docker exec "$C" rm -f "$FILE"
out=$(q "CALL partman.export_partition('t.ex', '$PART', '{\"overwrite\": true}')" 2>&1)
eq "after the partial file is removed, overwrite exports without an error" "$(grep -c '^ERROR' <<< "$out" | tr -d ' ')" "0"
eq "the manifest is verified with the rows of the partition" "$(q "SELECT CONCAT(status, '/', rows_table, '/', rows_exported) FROM partman.part_export WHERE partition_name = '$PART'")" "verified/400000/400000"
eq "one manifest row for the partition" "$(q "SELECT COUNT(*) FROM partman.part_export WHERE partition_name = '$PART'")" "1"
eq "the file has 400000 lines" "$(docker exec "$C" sh -c "wc -l < '$FILE'" | tr -d ' ')" "400000"
q "SELECT * FROM t.ex PARTITION ($PART) INTO OUTFILE '$REF' FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '\"' LINES TERMINATED BY '\\n'" >/dev/null 2>&1
eq "the file equals a plain SELECT INTO OUTFILE of the partition (SHA-256)" \
  "$(docker exec "$C" sha256sum "$FILE" | cut -d' ' -f1)" "$(docker exec "$C" sha256sum "$REF" | cut -d' ' -f1)"
eq "the file of the crash was partial: smaller than the finished one" "$([[ $PARTIAL -lt $(fsize "$FILE") ]] && echo yes)" "yes"
eq "the table is intact (count and checksum)" "$(sumcols)" "$WANT"
out=$(q "CALL partman.run_maintenance()" 2>&1)
eq "run_maintenance runs clean afterwards" "$(grep -c '^ERROR' <<< "$out" | tr -d ' ')/$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error' AND action <> 'export'")" "0/0"

tap_finish
