#!/usr/bin/env bash
# The copy up to D-1 of a huge-table conversion is killed in the middle (KILL of the connection running
# partition_data_proc, which sleeps a second between batches) and called again. After the kill: only whole batches landed,
# the marker and the position are kept, the data lock of the table is free (a dead connection releases it). The second call
# resumes and ends with the exact count, no duplicate and the same checksum as the source.
# Usage: test-conv-resume-kill.sh <container>   (PW in the environment)
C="${1:?usage: test-conv-resume-kill.sh <container>}"
source "$(dirname "$0")/../lib.sh"

tap_plan 15
START_DAY="$(q "SELECT CURDATE() - INTERVAL 10 DAY")"
q "CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id), KEY ix_v (v))"
q "INSERT INTO t.ev (created_at, v) SELECT NOW() - INTERVAL (a.N + 10 * b.N + 100 * c.N) MINUTE, a.N + 10 * b.N + 100 * c.N
     FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a,
          (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) b,
          (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9
           UNION SELECT 10 UNION SELECT 11 UNION SELECT 12 UNION SELECT 13 UNION SELECT 14 UNION SELECT 15 UNION SELECT 16 UNION SELECT 17 UNION SELECT 18 UNION SELECT 19) c"
q "CREATE TABLE t.ev_new LIKE t.ev"
q "ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at)"
q "CALL partman.create_partition('t.ev_new', 'created_at', '1 day', '{\"start_partition\": \"$START_DAY\", \"premake\": 2}')"
eq "setup: 2000 rows in the source" "$(q "SELECT COUNT(*) FROM t.ev")" "2000"

cid="$(q "SELECT id FROM partman.part_config WHERE table_name = 'ev_new'")"
q "CALL partman.partition_data_proc('t.ev_new', 't.ev', '{\"batch_size\": 100, \"sleep\": 1}')" >/dev/null 2>&1 &
copier=$!
# wait for at least two batches
for _ in $(seq 200); do
  [[ "$(q "SELECT COUNT(*) FROM t.ev_new")" -ge 200 ]] && break
  sleep 0.1
done
eq "the copy is running: the lock is held" "$(q "SELECT IS_FREE_LOCK('partman_data_${cid}')")" "0"
conn="$(q "SELECT IS_USED_LOCK('partman_data_${cid}')")"
if [[ -n "$conn" && "$conn" != NULL ]]; then pass "found the connection of the copy"; else fail "found the connection of the copy" "nobody holds the data lock"; fi
q "KILL $conn" >/dev/null 2>&1
wait "$copier"
# the lock of a dead connection is released by the server; give it a moment
for _ in $(seq 50); do [[ "$(q "SELECT IS_FREE_LOCK('partman_data_${cid}')")" = 1 ]] && break; sleep 0.1; done

copied="$(q "SELECT COUNT(*) FROM t.ev_new")"
eq "killed in the middle: some rows copied, not all" "$([[ $copied -ge 200 && $copied -lt 2000 ]] && echo yes)" "yes"
eq "only whole batches landed" "$((copied % 100))" "0"
eq "the marker stays" "$(q "SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = 'ev_new'")" "1"
eq "the position is kept" "$(q "SELECT partition_data_position IS NOT NULL FROM partman.part_config WHERE table_name = 'ev_new'")" "1"
eq "the data lock was released with the connection" "$(q "SELECT IS_FREE_LOCK('partman_data_${cid}')")" "1"
eq "the copied rows are the first ones by key: no gap" "$(q "SELECT MAX(id) - MIN(id) + 1 = COUNT(*) FROM t.ev_new")" "1"

out=$(q "CALL partman.partition_data_proc('t.ev_new', 't.ev', '{\"batch_size\": 100}')" 2>&1)
eq "the second call resumes without an error" "$out" ""
eq "the exact count" "$(q "SELECT COUNT(*) FROM t.ev_new")" "2000"
eq "no id twice" "$(q "SELECT COUNT(*) - COUNT(DISTINCT id) FROM t.ev_new")" "0"
eq "the same checksum as the source" "$(q "SELECT (SELECT SUM(CRC32(CONCAT_WS('|', id, created_at, v))) FROM t.ev_new) = (SELECT SUM(CRC32(CONCAT_WS('|', id, created_at, v))) FROM t.ev)")" "1"
eq "marker and position cleared" "$(q "SELECT CONCAT(partition_data_in_progress, '/', partition_data_position IS NULL) FROM partman.part_config WHERE table_name = 'ev_new'")" "0/1"
eq "nothing in pmax" "$(q "SELECT TABLE_ROWS FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'ev_new' AND PARTITION_NAME = 'pmax'")" "0"

tap_finish
