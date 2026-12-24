#!/usr/bin/env bash
# convert_cutover with a BINARY(16) primary key (UUIDv7 layout): the bytes are not utf8mb4 text, so the highest key is
# carried as X'..' and binary columns are checksummed as HEX. The routines are installed by a utf8mb4 client here: what
# CAST(.. AS CHAR) makes of the bytes depends on the client that created them, and with latin1 the defect does not show.
# Usage: test-fix-cutover-binary-key.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-cutover-binary-key.sh <container>}"
source "$(dirname "$0")/../lib.sh"
DIST="$MPM_TESTS_DIR/../dist/mysql_partman--$(tr -d '[:space:]' < "$MPM_TESTS_DIR/../VERSION").sql"

tap_plan 10
# leave the routines as the runner installed them
trap 'sql < "$DIST" >/dev/null 2>&1' EXIT
if out=$(sql --default-character-set=utf8mb4 < "$DIST" 2>&1); then pass "installed by a utf8mb4 client"; else fail "install" "$out"; fi

q "CREATE TABLE t.ev (id BINARY(16) NOT NULL, created_at DATETIME NOT NULL, b VARBINARY(8) NOT NULL, PRIMARY KEY (id))"
q "INSERT INTO t.ev VALUES (UNHEX('019A0000000070008000000000000001'), '2026-11-08 10:00:00', UNHEX('F1')),
     (UNHEX('019AF000000070008000000000000002'), '2026-11-09 10:00:00', UNHEX('F2'))"
q "CREATE TABLE t.ev_new LIKE t.ev"
q "ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at)"
q "CALL partman.create_partition('t.ev_new', 'created_at', '1 day', '{\"start_partition\": \"2026-11-08\", \"premake\": 2}')"
q "INSERT INTO t.ev_new SELECT * FROM t.ev"
q "INSERT INTO t.ev VALUES (UNHEX('019BFFFFFFFF7000BFFFFFFFFFFFFFF3'), '2026-11-10 08:00:00', UNHEX('F3'))"

q "UPDATE t.ev_new SET b = UNHEX('F9') WHERE b = UNHEX('F1')"
out=$(q "CALL partman.convert_verify('t.ev', 't.ev_new', '{\"where\": \"created_at < ''2026-11-10''\"}')" 2>&1)
eq "a different binary value is found by the checksum" "$(grep -c 'verification failed: checksum' <<< "$out")" "1"
q "UPDATE t.ev_new SET b = UNHEX('F1') WHERE b = UNHEX('F9')"

out=$(q "CALL partman.convert_cutover('t.ev', 't.ev_new', '{\"batch_size\": 1}')" 2>&1)
eq "cutover with a binary key" "$(grep ERROR <<< "$out")" ""
eq "the tail row is in the live table" "$(q "SELECT COUNT(*) FROM t.ev")" "3"
eq "one tail row" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'convert_cutover' AND message LIKE 'tail: 1 rows%'")" "1"
eq "the verification after the swap compared every row" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'convert_verify' AND message LIKE '%row_count 3 and checksum equal where %X''019BF%'")" "1"
q "INSERT INTO t.ev VALUES (UNHEX('019CFFFFFFFF7000BFFFFFFFFFFFFFF4'), '2026-11-10 09:00:00', UNHEX('F4'))"
out=$(q "CALL partman.convert_cutover('t.ev', 't.ev_new', '{\"rollback\": true}')" 2>&1)
eq "rollback" "$(grep ERROR <<< "$out")" ""
eq "every row in the plain table" "$(q "SELECT COUNT(*) FROM t.ev")" "4"
eq "every value" "$(q "SELECT GROUP_CONCAT(HEX(b) ORDER BY b) FROM t.ev")" "F1,F2,F3,F4"
eq "part_config names ev_new" "$(q "SELECT table_name FROM partman.part_config")" "ev_new"
tap_finish
