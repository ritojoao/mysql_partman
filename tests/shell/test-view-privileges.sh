#!/usr/bin/env bash
# The views partitions and status are SQL SECURITY DEFINER. An account with SELECT on the two views and no
# privilege on the managed schema: can it read them, what does it learn about tables it has no access to,
# and can it call anything that changes a table? The behaviour is documented in docs/architecture.md
# (Privileges) and docs/monitoring.md; this test pins it.
#
# Derivation of what that account sees (from the view definitions, nothing here was run against a server
# when this was written):
#   - status is FROM part_config (a base table read with the privileges of the definer), so there is one row
#     per managed table for every reader of the view: table_schema and table_name are visible, and so are
#     the log-derived columns (last_status, errors_24h, alerts_24h, maintenance_last_run).
#   - partitions and the partition columns of status read information_schema.PARTITIONS, which MySQL filters
#     by the privileges of the account running the query, not of the view definer. An account with no
#     privilege on t.vp therefore gets 0 rows from partitions, and status shows partitions = 0, premade = 0
#     and NULL oldest_partition / newest_partition.
#   - Table and schema names of managed tables are thus visible to an account that cannot see the table.
#     Partition names, bounds and row estimates are not. The views are not changed; the recommendation is
#     to grant SELECT on the views to operators only.
# Usage: test-view-privileges.sh <container>   (PW in the environment)
C="${1:?usage: test-view-privileges.sh <container>}"
source "$(dirname "$0")/../lib.sh"

VIEWER=mpm_viewer VIEWER_HOST='%' VIEWER_PW='Viewer-pw-1'
ACCT="'$VIEWER'@'$VIEWER_HOST'"

mysql_as() {   # mysql_as USER PASSWORD ARGS...
  local u="$1" p="$2"; shift 2
  if [[ -n "${MPM_HOST:-}" ]]; then
    MYSQL_PWD="$p" "${MPM_CLIENT:-mysql}" -h"$MPM_HOST" -P"${MPM_PORT:-3306}" -u"$u" "$@"
  else
    docker exec -i -e MYSQL_PWD="$p" "$C" "${MPM_CLIENT:-mysql}" -u"$u" "$@"
  fi
}
viewer() { mysql_as "$VIEWER" "$VIEWER_PW" -N -B -e "$1" 2>&1; }

cleanup() { q "DROP USER IF EXISTS $ACCT" >/dev/null 2>&1; }
trap cleanup EXIT

tap_plan 18
q "DROP USER IF EXISTS $ACCT" >/dev/null 2>&1

q "CREATE TABLE t.vp (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))"
do_sql "a managed table to look at" "CALL partman.create_parent('t.vp', 'created_at', 'time', '1 day', 3)"
layout=$(parts t vp)

q "CREATE USER $ACCT IDENTIFIED BY '$VIEWER_PW';
   GRANT SELECT ON partman.status TO $ACCT; GRANT SELECT ON partman.partitions TO $ACCT"
eq "the account holds only SELECT on the two views (USAGE line plus two grants)" \
  "$(q "SHOW GRANTS FOR $ACCT" | grep -c .)" "3"

# (1) the views can be read
eq "status can be selected" "$(viewer "SELECT COUNT(*) FROM partman.status WHERE table_name = 'vp'")" "1"
out=$(viewer "SELECT COUNT(*) FROM partman.partitions")
if [[ "$out" =~ ^[0-9]+$ ]]; then pass "partitions can be selected without error"; else fail "partitions can be selected without error" "$out"; fi

# (2) what the account sees about a table it has no privilege on
eq "status lists the managed table to an account with no privilege on it (name from part_config)" \
  "$(viewer "SELECT CONCAT(table_schema, '.', table_name) FROM partman.status WHERE table_name = 'vp'")" "t.vp"
eq_mysql "status: partitions and premade are 0 (information_schema is filtered by the caller)" \
  "$(viewer "SELECT CONCAT(\`partitions\`, '/', premade) FROM partman.status WHERE table_name = 'vp'")" "0/0" "information_schema.PARTITIONS is not filtered by the caller privileges there"
eq_mysql "status: no partition names for that account" \
  "$(viewer "SELECT CONCAT(oldest_partition IS NULL, newest_partition IS NULL) FROM partman.status WHERE table_name = 'vp'")" "11" "information_schema.PARTITIONS is not filtered by the caller privileges there"
eq_mysql "partitions: no rows for that table" \
  "$(viewer "SELECT COUNT(*) FROM partman.partitions WHERE table_name = 'vp'")" "0" "information_schema.PARTITIONS is not filtered by the caller privileges there"
eq "the table has partitions, so the zero is the filter and not an empty table" "$(parts t vp | tr ',' '\n' | grep -c .)" "5"
# control: a privilege on the table makes the partitions visible
q "GRANT SELECT ON t.vp TO $ACCT"
eq "with SELECT on the table the partitions show (control)" \
  "$(viewer "SELECT COUNT(*) > 0 FROM partman.partitions WHERE table_name = 'vp'")" "1"
q "REVOKE SELECT ON t.vp FROM $ACCT"
eq_mysql "after REVOKE the partitions are hidden again" \
  "$(viewer "SELECT COUNT(*) FROM partman.partitions WHERE table_name = 'vp'")" "0" "information_schema.PARTITIONS is not filtered by the caller privileges there"

# base tables behind the views stay closed
eq "part_config cannot be read directly" "$(viewer "SELECT COUNT(*) FROM partman.part_config" | grep -c 'SELECT command denied')" "1"
eq "part_log cannot be read directly" "$(viewer "SELECT COUNT(*) FROM partman.part_log" | grep -c 'SELECT command denied')" "1"

# (3) no mutating routine
eq "create_parent is refused" \
  "$(viewer "CALL partman.create_parent('t.vp', 'created_at', 'time', '1 day', 1)" | grep -ci 'execute command denied')" "1"
eq "run_maintenance is refused" "$(viewer "CALL partman.run_maintenance()" | grep -ci 'execute command denied')" "1"
eq "drop_partition_time is refused" \
  "$(viewer "CALL partman.drop_partition_time('t.vp', '1 day', 0, NULL, FALSE)" | grep -ci 'execute command denied')" "1"
eq "the layout did not change" "$(parts t vp)" "$layout"

# (4) cleanup
cleanup
eq "the account is gone" "$(q "SELECT COUNT(*) FROM mysql.user WHERE User = '$VIEWER'")" "0"
tap_finish
