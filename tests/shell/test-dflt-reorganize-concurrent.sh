#!/usr/bin/env bash
# The default (reorganize) method of partition_data_proc drains pmax while another session keeps inserting into the
# table, into an existing partition and into the pmax range: no insert fails, no row is lost or duplicated, rows
# that reach pmax after the last slice are drained by one more call, and nothing is logged as an error. Every
# assertion holds whether the writer ends before, during or after the drain.
# Usage: test-dflt-reorganize-concurrent.sh <container>   (PW in the environment)
C="${1:?usage: test-dflt-reorganize-concurrent.sh <container>}"
source "$(dirname "$0")/../lib.sh"

tap_plan 10
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
INITIAL=3000

q "CREATE TABLE t.w (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at))"
q "CALL partman.create_partition('t.w', 'created_at', '1 day', '{\"start_partition\": \"2026-11-10\", \"premake\": 1}')" >/dev/null
# 3000 rows beyond the last real partition: all of them wait in pmax
q "INSERT INTO t.w
   SELECT n, TIMESTAMP('2026-12-01 00:00:00') + INTERVAL (n % 20) DAY + INTERVAL n SECOND, n
     FROM (SELECT a.N + b.N * 10 + c.N * 100 + d.N * 1000 + 1 AS n
             FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a,
                  (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) b,
                  (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) c,
                  (SELECT 0 N UNION SELECT 1 UNION SELECT 2) d) x
    WHERE n <= $INITIAL"
[[ "$(q "SELECT COUNT(*) FROM t.w PARTITION (pmax)")" == "$INITIAL" ]] || echo "# setup: pmax does not hold the initial rows"
sum_before=$(q "SELECT SUM(v) FROM t.w")

# Writer: for 6 seconds, one single-row insert per round trip, alternating between an existing partition
# (2026-11-10) and the pmax range (December). Ids start at 100000, so they never collide with the initial rows.
echo 0 > "$work/ok"; echo 0 > "$work/fail"; echo 0 > "$work/pmax"
(
  ok=0 fail=0 pm=0 i=0
  end=$((SECONDS + 6))
  while (( SECONDS < end )); do
    i=$((i + 1))
    if (( i % 2 )); then
      ts="'2026-11-10 01:00:00' + INTERVAL $i SECOND"; into_pmax=0
    else
      ts="'2026-12-05 00:00:00' + INTERVAL $i SECOND"; into_pmax=1
    fi
    if q "INSERT INTO t.w VALUES ($((100000 + i)), $ts, 1)" >/dev/null 2>&1; then
      ok=$((ok + 1)); pm=$((pm + into_pmax))
    else
      fail=$((fail + 1))
    fi
  done
  echo "$ok" > "$work/ok"; echo "$fail" > "$work/fail"; echo "$pm" > "$work/pmax"
) &
writer=$!
sleep 1

out=$(q "CALL partman.partition_data_proc('t.w', NULL, '{\"batch_size\": 100}')" 2>&1)
rc=$?
if (( rc == 0 )); then pass "reorganize drain ran while the writer was inserting"; else fail "reorganize drain ran while the writer was inserting" "$out"; fi

wait "$writer"
w_ok=$(<"$work/ok"); w_fail=$(<"$work/fail"); w_pmax=$(<"$work/pmax")

eq "writer had no failed insert" "$w_fail" "0"
if (( w_ok > 0 )); then pass "writer inserted rows ($w_ok)"; else fail "writer inserted rows" "have: $w_ok" "want: more than 0"; fi
eq "no row lost or duplicated" "$(q "SELECT COUNT(*) FROM t.w")" "$((INITIAL + w_ok))"
eq "every id is there once" "$(q "SELECT COUNT(DISTINCT id) FROM t.w")" "$((INITIAL + w_ok))"
eq "initial rows unchanged (sum of v)" "$(q "SELECT SUM(v) FROM t.w WHERE id <= $INITIAL")" "$sum_before"
eq "writer rows all present" "$(q "SELECT COUNT(*) FROM t.w WHERE id > 100000")" "$w_ok"

left=$(q "SELECT COUNT(*) FROM t.w PARTITION (pmax)")
if (( left <= w_pmax )); then pass "rows left in pmax ($left) are late arrivals (at most $w_pmax)"; else fail "rows left in pmax are late arrivals" "have: $left" "want: at most $w_pmax"; fi

# The writer is stopped: one more plain call empties pmax (nothing to run when it is already empty)
if (( left > 0 )); then
  out=$(q "CALL partman.partition_data_proc('t.w', NULL, '{\"batch_size\": 100}')" 2>&1) || echo "# final drain: $out"
fi
eq "pmax empty after the final drain" "$(q "SELECT COUNT(*) FROM t.w PARTITION (pmax)")" "0"
eq "no error logged" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'w' AND status = 'error'")" "0"
tap_finish
