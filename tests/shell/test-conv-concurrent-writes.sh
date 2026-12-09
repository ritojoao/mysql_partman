#!/usr/bin/env bash
# Huge-table conversion with an application writing the whole time. Session W inserts into t.<name> in a loop and records
# every id the server acknowledged; the main session does the swap. Three ways to swap:
#   A. the guide's recipe: LOCK TABLES on both, the tail, one RENAME, UNLOCK. Writers wait, then write to the new table.
#      MySQL only: MariaDB refuses RENAME TABLE under LOCK TABLES (1192); there the test asserts the refusal.
#   B. RENAME first, the tail after, with the AUTO_INCREMENT of the new table raised beyond the old one before the swap.
#   C. as B without raising it: the new table hands out ids that the tail also carries. The primary key (id, created_at)
#      does not refuse the repeat, so the same id ends up twice in the table, silently. It documents why B needs the raise.
# In A and B every acknowledged row is in the final table exactly once, and the rows written between the last copy and the
# swap are found in the tail.
# Usage: test-conv-concurrent-writes.sh <container>   (PW in the environment)
C="${1:?usage: test-conv-concurrent-writes.sh <container>}"
source "$(dirname "$0")/../lib.sh"

tap_plan 25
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
  q "ALTER TABLE t.$n AUTO_INCREMENT = 201"   # ids 1..200, counter 201 (a bulk INSERT ... SELECT would reserve more)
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
wait_acked() {   # wait until at least $1 ids were acknowledged
  for _ in $(seq 400); do [[ "$(acked)" -ge "$1" ]] && return 0; sleep 0.1; done
  return 1
}
errors() { grep -c . "$WORK/errors" | tr -d ' '; }

# ---- A. the guide's recipe: LOCK TABLES, tail, RENAME, UNLOCK -------------------------------------------------------
setup wa
eq "A setup: 200 rows copied" "$(q "SELECT COUNT(*) FROM t.wa_new")" "200"
start_writer wa
wait_acked 15 && pass "A writer is running (15 rows acknowledged)" || fail "A writer is running" "acked: $(acked)"
before_swap=$(acked)
q "SELECT MAX(id) INTO @copied FROM t.wa_new;
   LOCK TABLES t.wa WRITE, t.wa_new WRITE;
   INSERT INTO t.wa_new SELECT * FROM t.wa WHERE id > @copied;
   RENAME TABLE t.wa TO t.wa_old, t.wa_new TO t.wa;
   UNLOCK TABLES" > "$WORK/swap_a.out" 2>&1
if is_mariadb; then
  # MariaDB refuses RENAME TABLE while the session holds LOCK TABLES: the recipe of the guide needs MySQL (see
  # tests/pending/test-conv-mariadb-lock-tables-rename.sql); on MariaDB use B or C below.
  stop_writer
  eq "A on MariaDB RENAME under LOCK TABLES is refused with 1192" "$(grep -c 'ERROR 1192' "$WORK/swap_a.out" | tr -d ' ')" "1"
  eq "A on MariaDB nothing was renamed: wa is plain, wa_new exists, wa_old does not" \
     "$(q "SELECT CONCAT((SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'wa' AND PARTITION_NAME IS NOT NULL), (SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'wa_new'), (SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'wa_old'))")" "010"
  for _ in $(seq 9); do skip "A swap checks" "mariadb: RENAME TABLE under LOCK TABLES is refused (1192)"; done
else
eq "A swap succeeded" "$(grep -c ERROR "$WORK/swap_a.out" | tr -d ' ')" "0"
after_swap=$(acked)
wait_acked $((after_swap + 5)) && pass "A writer kept going after the swap (5 more rows)" || fail "A writer kept going after the swap" "acked: $(acked)"
stop_writer
eq "A the writer saw no error" "$(errors)" "0"
total=$(acked)
eq "A rows in the final table: 200 and every acknowledged one" "$(q "SELECT COUNT(*) FROM t.wa")" "$((200 + total))"
eq "A every acknowledged id is in the final table, once" "$(q "SELECT id FROM t.wa WHERE v >= 1000 ORDER BY id")" "$(sort -n "$WORK/acked")"
eq "A the tail was not empty: rows written after the last copy are in ev_old and in ev" \
   "$(q "SELECT COUNT(*) > 0 FROM t.wa_old o WHERE o.v >= 1000 AND EXISTS (SELECT 1 FROM t.wa x WHERE x.id = o.id)")" "1"
eq "A every row of the old table is in the new one" "$(q "SELECT COUNT(*) FROM t.wa_old o WHERE NOT EXISTS (SELECT 1 FROM t.wa x WHERE x.id = o.id AND x.created_at = o.created_at AND x.v = o.v)")" "0"
eq "A the old table holds only what came before the swap" "$(q "SELECT COUNT(*) FROM t.wa_old")" "$(q "SELECT COUNT(*) FROM t.wa WHERE id <= (SELECT MAX(id) FROM t.wa_old)")"
eq "A the rows written after the swap are only in the new table" "$(q "SELECT COUNT(*) FROM t.wa WHERE id > (SELECT MAX(id) FROM t.wa_old)")" "$((total - $(q "SELECT COUNT(*) - 200 FROM t.wa_old")))"
eq "A the writer wrote before the swap too" "$([[ $before_swap -ge 15 ]] && echo yes)" "yes"
eq "A nothing in pmax" "$(q "SELECT TABLE_ROWS FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'wa' AND PARTITION_NAME = 'pmax'")" "0"
fi

# ---- B. RENAME first, then the tail; the new AUTO_INCREMENT raised before the swap -----------------------------------
setup wb
start_writer wb
wait_acked 15 && pass "B writer is running" || fail "B writer is running" "acked: $(acked)"
wm=$(q "SELECT MAX(id) FROM t.wb_new")
# the counter of the new table, beyond any id the old one can hand out before the RENAME
q "SET @c = (SELECT AUTO_INCREMENT FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'wb') + 100000;
   SET @s = CONCAT('ALTER TABLE t.wb_new AUTO_INCREMENT = ', @c); PREPARE p FROM @s; EXECUTE p; DEALLOCATE PREPARE p" > "$WORK/bump.out" 2>&1
eq "B the counter of the new table was raised" "$(grep -c ERROR "$WORK/bump.out" | tr -d ' ')" "0"
q "RENAME TABLE t.wb TO t.wb_old, t.wb_new TO t.wb" > "$WORK/swap_b.out" 2>&1
eq "B one RENAME, no table lock, succeeded" "$(grep -c ERROR "$WORK/swap_b.out" | tr -d ' ')" "0"
a=$(acked); wait_acked $((a + 5)) >/dev/null
out=$(q "INSERT INTO t.wb SELECT * FROM t.wb_old WHERE id > $wm" 2>&1)
eq "B the tail succeeded" "$out" ""
wait_acked $(($(acked) + 3)) >/dev/null
stop_writer
total=$(acked)
eq "B the writer saw no error" "$(errors)" "0"
eq "B rows in the final table: 200 and every acknowledged one" "$(q "SELECT COUNT(*) FROM t.wb")" "$((200 + total))"
eq "B every acknowledged id is in the final table, once" "$(q "SELECT id FROM t.wb WHERE v >= 1000 ORDER BY id")" "$(sort -n "$WORK/acked")"
eq "B the old table has no row the new one lacks" "$(q "SELECT COUNT(*) FROM t.wb_old o WHERE NOT EXISTS (SELECT 1 FROM t.wb x WHERE x.id = o.id AND x.v = o.v)")" "0"

# ---- C. RENAME first, the counter of the new table not raised ---------------------------------------------------------
setup wc
start_writer wc
wait_acked 15 && pass "C writer is running" || fail "C writer is running" "acked: $(acked)"
wm=$(q "SELECT MAX(id) FROM t.wc_new")
# The new table hands out the ids the old one already gave. Keep the writer going for 2 s more before the RENAME, so a
# reused id gets a created_at at least one second later than in the old table: with a fast writer, both could fall in
# the same second and the tail then hit a real duplicate of (id, created_at) (seen once on mysql:8.0.39).
sleep 2
q "RENAME TABLE t.wc TO t.wc_old, t.wc_new TO t.wc" > "$WORK/swap_c.out" 2>&1
a=$(acked); wait_acked $((a + 5)) >/dev/null
stop_writer
total=$(acked)
out=$(q "INSERT INTO t.wc SELECT * FROM t.wc_old WHERE id > $wm" 2>&1)
eq "C the plain INSERT tail raises no error, although the new table reused ids of the old one" "$out" ""
eq "C no row is lost" "$(q "SELECT COUNT(*) FROM t.wc")" "$((200 + total))"
# the primary key of the partitioned table is (id, created_at): the same id with another created_at is no duplicate for it
eq "C but ids are now duplicated (the key is (id, created_at), so the server does not refuse them): ids repeated > 0" \
   "$(q "SELECT COUNT(*) - COUNT(DISTINCT id) > 0 FROM t.wc")" "1"

tap_finish
