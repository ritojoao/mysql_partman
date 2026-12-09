#!/usr/bin/env bash
# The swap RENAME of a huge-table conversion, seen from other sessions.
#   1. Atomic: three reader sessions SELECT from t.ev in a loop while another session swaps ev and ev_new many times
#      with one RENAME TABLE (a three-way rename, because the two tables trade names). No reader ever gets "table
#      doesn't exist"; every answer is a whole table (200 rows), and readers see both tables, so they did read across swaps.
#   2. A transaction open on ev blocks the RENAME (metadata lock). With lock_wait_timeout short the RENAME aborts with 1205,
#      both tables keep their names and contents, and the same RENAME succeeds once the transaction has ended.
# Usage: test-conv-rename-atomic.sh <container>   (PW in the environment)
C="${1:?usage: test-conv-rename-atomic.sh <container>}"
source "$(dirname "$0")/../lib.sh"

tap_plan 19
TAB=$'	'
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
START_DAY="$(q "SELECT CURDATE() - INTERVAL 5 DAY")"

# setup NAME: NAME plain with 200 rows tagged 'old', NAME_new partitioned with the same rows tagged 'new'
setup() {
  local n="$1"
  q "CREATE TABLE t.$n (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, tag VARCHAR(3) NOT NULL DEFAULT 'old', PRIMARY KEY (id))"
  q "INSERT INTO t.$n (created_at) SELECT NOW() - INTERVAL (a.N + 10 * b.N) HOUR
       FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a,
            (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9
             UNION SELECT 10 UNION SELECT 11 UNION SELECT 12 UNION SELECT 13 UNION SELECT 14 UNION SELECT 15 UNION SELECT 16 UNION SELECT 17 UNION SELECT 18 UNION SELECT 19) b"
  q "CREATE TABLE t.${n}_new LIKE t.$n"
  q "ALTER TABLE t.${n}_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at)"
  q "CALL partman.create_partition('t.${n}_new', 'created_at', '1 day', '{\"start_partition\": \"$START_DAY\", \"premake\": 2}')"
  q "CALL partman.partition_data_proc('t.${n}_new', 't.$n', '{\"batch_size\": 100}')"
  q "UPDATE t.${n}_new SET tag = 'new'"
}
partitioned() { q "SELECT COUNT(*) > 0 FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = '$1' AND PARTITION_NAME IS NOT NULL"; }

# ---- 1. readers while the names are swapped ---------------------------------------------------------------------------
setup ev
eq "setup: ev plain with 200 rows" "$(q "SELECT COUNT(*) FROM t.ev WHERE tag = 'old'")" "200"
eq "setup: ev_new partitioned with the same 200 rows" "$(q "SELECT COUNT(*) FROM t.ev_new WHERE tag = 'new'")" "200"

swaps=200
reads=2000
for r in 1 2 3; do
  ( for _ in $(seq "$reads"); do echo "SELECT tag, COUNT(*) FROM t.ev GROUP BY tag;"; done | sql --force > "$WORK/reader$r.out" 2>&1 ) &
  readers="$readers $!"
done
( for _ in $(seq "$swaps"); do echo "RENAME TABLE t.ev TO t.ev_swap, t.ev_new TO t.ev, t.ev_swap TO t.ev_new;"; done | sql --force > "$WORK/swapper.out" 2>&1 ) &
swapper=$!
# shellcheck disable=SC2086
wait $readers "$swapper"

cat "$WORK"/reader*.out > "$WORK/all.out"
eq "the swapper ran every swap without an error" "$(grep -c ERROR "$WORK/swapper.out" | tr -d ' ')" "0"
eq "no reader got an error (no 'table doesn't exist')" "$(grep -c ERROR "$WORK/all.out" | tr -d ' ')" "0"
eq "every read answered" "$(grep -c "${TAB}200$" "$WORK/all.out" | tr -d ' ')" "$((3 * reads))"
eq "every answer is one whole table: 200 rows, one tag" "$(grep -vc '^\(old\|new\)	200$' "$WORK/all.out" | tr -d ' ')" "0"
eq "readers saw the old table" "$([[ $(grep -c '^old	200$' "$WORK/all.out") -gt 0 ]] && echo yes)" "yes"
eq "readers saw the new table: the reads straddled swaps" "$([[ $(grep -c '^new	200$' "$WORK/all.out") -gt 0 ]] && echo yes)" "yes"
# an even number of three-way swaps leaves the names where they started
eq "after $swaps swaps ev is the plain table again" "$(partitioned ev)" "0"
eq "and ev_new the partitioned one" "$(partitioned ev_new)" "1"
eq "no helper table is left" "$(q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'ev_swap'")" "0"

# ---- 2. a transaction open on the table, lock_wait_timeout short ---------------------------------------------------
setup lw
q "START TRANSACTION; SELECT COUNT(*) FROM t.lw; SELECT SLEEP(12); COMMIT" > "$WORK/holder.out" 2>&1 &
holder=$!
for _ in $(seq 100); do
  [[ "$(q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE INFO LIKE 'SELECT SLEEP(12)%'")" -ge 1 ]] && break
  sleep 0.1
done
start=$(date +%s)
out=$(q "SET SESSION lock_wait_timeout = 2; RENAME TABLE t.lw TO t.lw_old, t.lw_new TO t.lw" 2>&1)
elapsed=$(( $(date +%s) - start ))
if grep -q 'ERROR 1205' <<< "$out"; then pass "the RENAME aborts with 1205 (lock wait timeout)"; else fail "the RENAME aborts with 1205" "$out"; fi
eq "it gave up after about the 2 seconds asked for" "$([[ $elapsed -ge 2 && $elapsed -le 8 ]] && echo yes)" "yes"
eq "lw is still the plain table" "$(partitioned lw)" "0"
eq "lw_new is still the partitioned one" "$(partitioned lw_new)" "1"
eq "no half-done rename: lw_old does not exist" "$(q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'lw_old'")" "0"
eq "lw has its rows" "$(q "SELECT COUNT(*), MIN(tag) FROM t.lw")" "200	old"
wait "$holder"
# the same RENAME once nothing holds the table
out=$(q "SET SESSION lock_wait_timeout = 2; RENAME TABLE t.lw TO t.lw_old, t.lw_new TO t.lw" 2>&1)
eq "after the transaction ended the same RENAME succeeds" "$out" ""
eq "and lw is the partitioned table" "$(partitioned lw)" "1"

tap_finish
