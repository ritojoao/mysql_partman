#!/usr/bin/env bash
# Routines keep the sql_mode of the installer. Installed with sql_mode = '', create_partition must still refuse
# options that are not JSON (MariaDB) and a control column value that does not decode to a time.
# Usage: test-fix-create-sql-mode.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-create-sql-mode.sh <container>}"
source "$(dirname "$0")/../lib.sh"

ROOT="$MPM_TESTS_DIR/.."
# install PREFIX: reinstall the routines under test, after the statement PREFIX
install() {
  { echo "$1 USE partman;"
    cat "$ROOT/sql/functions/_value_to_time.sql" "$ROOT/sql/procedures/_decode_value_by.sql" \
        "$ROOT/sql/procedures/_create_partition.sql"; } | sql
}
trap 'install ""' EXIT

tap_plan 8
do_sql "server is up" "SELECT 1"
install "SET SESSION sql_mode = '';"
partitions() { q "SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = '$1' AND PARTITION_NAME IS NOT NULL"; }

q "CREATE TABLE t.js (id BIGINT NOT NULL, d DATE NOT NULL, PRIMARY KEY (id, d))"
out=$(q "CALL partman.create_partition('t.js', 'd', '1 day', '{\"dry_run\": true,, \"pmax\": false}')" 2>&1); rc=$?
if (( rc != 0 )); then pass "malformed options raise"; else fail "malformed options raise" "$out"; fi
if is_mariadb; then
  if grep -q "partman: options must be a JSON object" <<< "$out"; then pass "with the partman message"
  else fail "with the partman message" "$out"; fi
else
  skip "with the partman message" "MySQL rejects the JSON parameter itself"
fi
eq "the table stays unpartitioned" "$(partitions js)" "0"

q "CREATE TABLE t.tx (id BIGINT NOT NULL, c VARCHAR(19) NOT NULL, PRIMARY KEY (id, c))"
q "INSERT INTO t.tx VALUES (1, '!bad'), (2, '2023-05-01 00:00:00')"
call="CALL partman.create_partition('t.tx', 'c', '1 month', '{\"text_format\": \"datetime\", \"allow_copy\": true}')"
out=$(q "$call" 2>&1); rc=$?
if (( rc != 0 )) && grep -q "partman: the smallest value of the control column is not a valid time" <<< "$out"; then pass "a smallest value that is not a time is refused"
else fail "a smallest value that is not a time is refused" "exit $rc" "$out"; fi
eq "not partitioned" "$(partitions tx)" "0"
q "UPDATE t.tx SET c = 'zzz' WHERE id = 1"
out=$(q "$call" 2>&1); rc=$?
if (( rc != 0 )) && grep -q "partman: the largest value of the control column is not a valid time" <<< "$out"; then pass "a largest value that is not a time is refused"
else fail "a largest value that is not a time is refused" "exit $rc" "$out"; fi
q "UPDATE t.tx SET c = '2023-04-01 00:00:00' WHERE id = 1"
do_sql "valid values are accepted" "$call"
tap_finish
