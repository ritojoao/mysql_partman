#!/usr/bin/env bash
# convert_cutover while another session keeps inserting into the table, one row per statement. The invariant: every
# acknowledged row appears exactly once in the final table, no id twice, the writer sees no error, and the counter
# raised before the RENAME keeps the new table from reusing ids of the old one. Same sequence on MySQL and MariaDB
# (no LOCK TABLES). Compare tests/shell/test-conv-concurrent-writes.sh, which pins the hand-made recipes.
# Usage: test-conv-cutover-concurrent-writes.sh <container>   (PW in the environment)
C="${1:?usage: test-conv-cutover-concurrent-writes.sh <container>}"
source "$(dirname "$0")/../lib.sh"

tap_plan 11
WORK="$(mktemp -d)"
STOP="$WORK/stop"
WRITER_PID=""
cleanup() { touch "$STOP"; [[ -n "$WRITER_PID" ]] && kill "$WRITER_PID" 2>/dev/null; rm -rf "$WORK"; }
trap cleanup EXIT

START_DAY="$(q "SELECT CURDATE() - INTERVAL 10 DAY")"

# setup NAME: NAME with 200 rows (v < 1000), NAME_new partitioned and fully copied
setup() {
  local n="$1"
  q "CREATE TABLE t.$n (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id), KEY ix_v (v))"
  q "INSERT INTO t.$n (created_at, v) SELECT NOW() - INTERVAL (a.N + 10 * b.N) HOUR, a.N + 10 * b.N
       FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a,
            (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9
             UNION SELECT 10 UNION SELECT 11 UNION SELECT 12 UNION SELECT 13 UNION SELECT 14 UNION SELECT 15 UNION SELECT 16 UNION SELECT 17 UNION SELECT 18 UNION SELECT 19) b"
  q "ALTER TABLE t.$n AUTO_INCREMENT = 201"
  q "CREATE TABLE t.${n}_new LIKE t.$n"
  q "ALTER TABLE t.${n}_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at)"
  q "CALL partman.create_partition('t.${n}_new', 'created_at', '1 day', '{\"start_partition\": \"$START_DAY\", \"premake\": 4}')"
  q "CALL partman.partition_data_proc('t.${n}_new', 't.$n', '{\"batch_size\": 100}')"
}

# start_writer NAME: loop of single-row INSERTs into t.NAME; acknowledged ids go to $WORK/acked, failures to $WORK/errors
start_writer() {
  local n="$1"
  : > "$WORK/acked"; : > "$WORK/errors"; rm -f "$STOP"
  (
    i=0
    while [[ ! -e "$STOP" ]]; do
      if id=$(q "INSERT INTO t.$n (created_at, v) VALUES (NOW(), $((1000 + i))); SELECT LAST_INSERT_ID()" 2>>"$WORK/errors"); then
        echo "$id" >> "$WORK/acked"
      fi
      i=$((i + 1))
    done
  ) &
  WRITER_PID=$!
}
stop_writer() { touch "$STOP"; wait "$WRITER_PID" 2>/dev/null; WRITER_PID=""; }
acked() { wc -l < "$WORK/acked" | tr -d ' '; }
wait_acked() { for _ in $(seq 400); do [[ "$(acked)" -ge "$1" ]] && return 0; sleep 0.1; done; return 1; }
errors() { grep -c . "$WORK/errors" | tr -d ' '; }

setup cw
start_writer cw
wait_acked 15 && pass "the writer is running" || fail "the writer is running" "acked: $(acked)"
# rows written after the copy and before the cutover are the tail
out=$(q "CALL partman.convert_cutover('t.cw', 't.cw_new', '{\"batch_size\": 10}')" 2>&1)
grep -q ERROR <<< "$out" && echo "# have: $out"
eq "convert_cutover under writes: no error" "$(grep -c ERROR <<< "$out" | tr -d ' ')" "0"
a=$(acked); wait_acked $((a + 10)) >/dev/null
stop_writer
total=$(acked)
eq "the writer saw no error" "$(errors)" "0"
eq "cw is the partitioned table" "$(q "SELECT COUNT(*) > 0 FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'cw' AND PARTITION_NAME IS NOT NULL")" "1"
eq "rows in the final table: 200 and every acknowledged one" "$(q "SELECT COUNT(*) FROM t.cw")" "$((200 + total))"
eq "every acknowledged id is in the final table, once" "$(q "SELECT id FROM t.cw WHERE v >= 1000 ORDER BY id")" "$(sort -n "$WORK/acked")"
eq "no id twice" "$(q "SELECT COUNT(*) - COUNT(DISTINCT id) FROM t.cw")" "0"
eq "the old table has no row the new one lacks" "$(q "SELECT COUNT(*) FROM t.cw_old o WHERE NOT EXISTS (SELECT 1 FROM t.cw x WHERE x.id = o.id AND x.v = o.v)")" "0"
eq "the ids written after the swap are above the margin: no id of the old table reused" "$(q "SELECT COUNT(*) FROM t.cw n WHERE n.id NOT IN (SELECT id FROM t.cw_old) AND n.id <= (SELECT MAX(id) FROM t.cw_old)")" "0"
eq "part_config names cw" "$(q "SELECT table_name FROM partman.part_config")" "cw"
eq "no error logged by the cutover" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'convert_cutover' AND status = 'error'")" "0"

tap_finish
