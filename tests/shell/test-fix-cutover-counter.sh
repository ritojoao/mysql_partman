#!/usr/bin/env bash
# convert_cutover while the old table keeps taking inserts after the AUTO_INCREMENT of the new one was raised.
# A: rows inserted between two attempts of the RENAME: the counter is raised again before the next attempt.
# B: rows inserted past the margin during one attempt, by the transaction the RENAME waits for: the call fails with
#    "id collision" (part_config naming the live table), every row of the old table copied or kept.
# Usage: test-fix-cutover-counter.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-cutover-counter.sh <container>}"
source "$(dirname "$0")/../lib.sh"

tap_plan 9
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
START_DAY="$(q "SELECT CURDATE() - INTERVAL 5 DAY")"
ROWS="(SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9)"
many() { echo "INSERT INTO t.$1 (created_at) SELECT NOW() FROM $ROWS a, $ROWS b, $ROWS c"; }
setup() {
  q "CREATE TABLE t.$1 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id))"
  q "INSERT INTO t.$1 (created_at) VALUES (NOW()), (NOW()), (NOW())"
  q "CREATE TABLE t.$1_new LIKE t.$1"
  q "ALTER TABLE t.$1_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at)"
  q "CALL partman.create_partition('t.$1_new', 'created_at', '1 day', '{\"start_partition\": \"$START_DAY\", \"premake\": 2}')"
  q "CALL partman.partition_data_proc('t.$1_new', 't.$1', NULL)"
}
running() { for _ in $(seq 200); do [[ "$(q "$1")" -ge 1 ]] && return 0; sleep 0.1; done; return 1; }

setup ra
q "UPDATE partman.part_config SET lock_retries = 5, lock_retry_sleep = 4 WHERE table_name = 'ra_new'"
q "START TRANSACTION; SELECT COUNT(*) FROM t.ra; SELECT SLEEP(60); COMMIT" > "$WORK/holder" 2>&1 &
holder=$!
running "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE INFO LIKE 'SELECT SLEEP(60)%'"
q "CALL partman.convert_cutover('t.ra', 't.ra_new', '{\"lock_wait_timeout\": 1, \"auto_increment_margin\": 100}')" > "$WORK/a.out" 2>&1 &
call=$!
running "SELECT COUNT(*) FROM partman.part_log WHERE status = 'retry' AND statement LIKE 'RENAME TABLE%'"
q "$(many ra)"
q "KILL $(q "SELECT ID FROM information_schema.PROCESSLIST WHERE INFO LIKE 'SELECT SLEEP(60)%'")"
wait "$holder" 2>/dev/null
wait "$call"
eq "A: the call succeeds" "$(grep -c ERROR "$WORK/a.out")" "0"
eq "A: the counter was raised again before a later attempt" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'ra_new' AND status = 'ok' AND statement LIKE 'ALTER TABLE%AUTO_INCREMENT%'")" "2"
q "INSERT INTO t.ra (created_at) VALUES (NOW())"
eq "A: the next id keeps the margin over the old table" "$(q "SELECT (SELECT MAX(id) FROM t.ra) >= (SELECT MAX(id) FROM t.ra_old) + 100")" "1"

setup rb
q "START TRANSACTION; INSERT INTO t.rb (created_at) VALUES (NOW()); SELECT SLEEP(6); $(many rb); COMMIT" > "$WORK/holder" 2>&1 &
holder=$!
running "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE INFO LIKE 'SELECT SLEEP(6)%'"
out=$(q "CALL partman.convert_cutover('t.rb', 't.rb_new', '{\"lock_wait_timeout\": 30, \"auto_increment_margin\": 100}')" 2>&1)
wait "$holder"
if grep -q 'partman: id collision, ids ' <<< "$out"; then pass "B: the call fails with 'id collision'"; else fail "B: id collision" "$out" "$(cat "$WORK/holder")"; fi
eq "B: the names are swapped" "$(q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME IN ('rb', 'rb_old', 'rb_new')")" "2"
eq "B: part_config names the live table" "$(q "SELECT COUNT(*) FROM partman.part_config WHERE table_name = 'rb'")" "1"
eq "B: the old table holds every row" "$(q "SELECT COUNT(*) FROM t.rb_old")" "1004"
eq "B: and the live table has them" "$(q "SELECT COUNT(*) FROM t.rb")" "1004"
eq "B: the failure is logged" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'rb' AND status = 'error' AND message LIKE 'failed after the RENAME%id collision%'")" "1"

tap_finish
