#!/usr/bin/env bash
# run_analyze does nothing on a read-only server while skip_read_only is on. The caller is an account without
# SUPER-like privileges: ANALYZE TABLE is allowed to it under read_only and would be written to the binary log.
# SET GLOBAL is fine in a test; the trap puts the server back, also on failure.
# Usage: test-fix-maintain-analyze-read-only.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-maintain-analyze-read-only.sh <container>}"
source "$(dirname "$0")/../lib.sh"

cleanup() { q "SET GLOBAL read_only = 0" >/dev/null 2>&1; q "DROP USER IF EXISTS mpm_ro@'%'" >/dev/null 2>&1; }
trap cleanup EXIT
as_ro() { docker exec -i -e MYSQL_PWD=mpm-ro "$C" "${MPM_CLIENT:-mysql}" -umpm_ro -h127.0.0.1 -N -B -e "$1" 2>&1; }
pos() {
  if is_mariadb; then q "SELECT @@global.gtid_binlog_pos"
  else q "SHOW BINARY LOG STATUS" 2>/dev/null | cut -f1,2 || q "SHOW MASTER STATUS" | cut -f1,2; fi
}

tap_plan 7
q "CREATE TABLE t.aro (id INT NOT NULL PRIMARY KEY)"
do_sql "create_parent" "CALL partman.create_parent('t.aro', 'id', 'id', '10', 1)"
q "CREATE USER mpm_ro@'%' IDENTIFIED BY 'mpm-ro'"
q "GRANT SELECT, INSERT, EXECUTE ON partman.* TO mpm_ro@'%'"
q "GRANT SELECT, INSERT ON t.* TO mpm_ro@'%'"
q "SET GLOBAL read_only = 1"
before_log=$(q "SELECT COUNT(*) FROM partman.part_log")
before_pos=$(pos)

out=$(as_ro "CALL partman.run_analyze('t.aro')")
[[ "$out" == *"partman: server is read only"* ]] && pass "one table: refused with the reason" || fail "one table: refused with the reason" "have: $out"
out=$(as_ro "CALL partman.run_analyze(NULL)"); rc=$?
eq "all tables: exit status 0" "$rc" "0"
[[ "$out" == *note*"server is read only"* ]] && pass "all tables: a note with the reason" || fail "all tables: a note with the reason" "have: $out"
eq "nothing logged" "$(q "SELECT COUNT(*) FROM partman.part_log")" "$before_log"
eq "nothing written to the binary log" "$(pos)" "$before_pos"

q "SET GLOBAL read_only = 0"
out=$(as_ro "CALL partman.run_analyze('t.aro')")
[[ "$out" == *t.aro*analyze*OK* ]] && pass "writable again: analyzed" || fail "writable again: analyzed" "have: $out"
tap_finish
