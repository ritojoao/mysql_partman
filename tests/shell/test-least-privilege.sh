#!/usr/bin/env bash
# Least-privilege install (bin/create_definer.sql): the account it creates owns every routine, and an
# application user with only EXECUTE on partman can run the whole feature set. Also checks the variant
# with grants per schema, the failure when a grant is missing, and the long-transaction pre-check.
# partman is replaced by a build with --definer for the duration of the test and the normal build is
# installed again at the end (also on failure), so the files after this one see the usual root install.
# Usage: test-least-privilege.sh <container>   (PW in the environment)
C="${1:?usage: test-least-privilege.sh <container>}"
source "$(dirname "$0")/../lib.sh"
ROOT="$(cd "$MPM_TESTS_DIR/.." && pwd)"

OWNER=partman_owner OWNER_HOST=localhost OWNER_PW='Owner-pw-1'
APP=mpm_app APP_HOST='%' APP_PW='App-pw-1'
[[ -n "${MPM_HOST:-}" ]] && OWNER_HOST='%'   # run-local.sh reaches the server over the network
OWNER_ACCT="'$OWNER'@'$OWNER_HOST'"
WORK="$(mktemp -d)"

mysql_as() {   # mysql_as USER PASSWORD ARGS...
  local u="$1" p="$2"; shift 2
  if [[ -n "${MPM_HOST:-}" ]]; then
    MYSQL_PWD="$p" "${MPM_CLIENT:-mysql}" -h"$MPM_HOST" -P"${MPM_PORT:-3306}" -u"$u" "$@"
  else
    docker exec -i -e MYSQL_PWD="$p" "$C" "${MPM_CLIENT:-mysql}" -u"$u" "$@"   # socket: the host is then localhost
  fi
}
# app TIMESTAMP SQL: run SQL as the application user with the session clock fixed at TIMESTAMP.
app() { mysql_as "$APP" "$APP_PW" -N -B -e "SET timestamp = UNIX_TIMESTAMP('$1'); $2" 2>&1; }

cleanup() {
  q "DROP USER IF EXISTS $OWNER_ACCT, '$APP'@'$APP_HOST'" >/dev/null 2>&1
  q "DROP DATABASE IF EXISTS partman" >/dev/null 2>&1
  q "DROP DATABASE IF EXISTS u" >/dev/null 2>&1
  local dist; dist="$("$ROOT/build.sh" 2>/dev/null)" && sql < "$dist" >/dev/null 2>&1
  rm -rf "$WORK"
}
trap cleanup EXIT

tap_plan 53
q "DROP USER IF EXISTS $OWNER_ACCT, '$APP'@'$APP_HOST'" >/dev/null 2>&1

# --- the account ---------------------------------------------------------------------------------
sed -e "s/CHANGE_ME_before_running/$OWNER_PW/" -e "s/^SET @partman_owner_host = .*/SET @partman_owner_host = '$OWNER_HOST';/" \
  "$ROOT/bin/create_definer.sql" > "$WORK/create_definer.sql"
if out=$(sql < "$WORK/create_definer.sql" 2>&1); then pass "create_definer.sql runs"; else fail "create_definer.sql runs" "$out"; fi
if out=$(sql < "$WORK/create_definer.sql" 2>&1); then pass "create_definer.sql runs again"; else fail "create_definer.sql runs again" "$out"; fi
grants=$(q "SHOW GRANTS FOR $OWNER_ACCT")
eq "the account exists" "$(q "SELECT COUNT(*) FROM mysql.user WHERE User = '$OWNER' AND Host = '$OWNER_HOST'")" "1"
if grep -Eq 'SUPER|ALL PRIVILEGES|GRANT OPTION|CREATE USER|SHUTDOWN|RELOAD|FILE|CREATE ROLE|SYSTEM_VARIABLES_ADMIN|SET_USER_ID' <<< "$grants"; then
  fail "no administrative privilege" "$grants"
else
  pass "no SUPER, FILE, RELOAD, CREATE USER, GRANT OPTION or dynamic admin privilege"
fi
eq "password from the settings works" "$(mysql_as "$OWNER" "$OWNER_PW" -N -B -e 'SELECT 1' 2>&1)" "1"

# --- install as that account ---------------------------------------------------------------------
if def="$("$ROOT/build.sh" --definer "$OWNER@$OWNER_HOST" 2>&1)" && cp "$def" "$WORK/definer-build.sql"; then
  pass "build.sh --definer"
else
  fail "build.sh --definer" "$def"
fi
eq "the build names the owner as definer" \
  "$(grep -c "DEFINER=\`$OWNER\`@\`$OWNER_HOST\`" "$WORK/definer-build.sql")" \
  "$(grep -cE '^CREATE (DEFINER|OR REPLACE DEFINER)' "$WORK/definer-build.sql")"
q "DROP DATABASE partman" >/dev/null 2>&1
# MySQL wants SUPER to create a stored function while binary logging is on, unless the server has
# log_bin_trust_function_creators = 1 (an admin setting, the RDS/Aurora default). SUPER is the one
# thing the owner must not have, so the server setting is a prerequisite and the failure must say so.
TRUST_WAS=$(q "SELECT @@GLOBAL.log_bin_trust_function_creators")
if [[ "$(q "SELECT @@log_bin")" == "1" && "$TRUST_WAS" == "0" ]]; then
  out=$(mysql_as "$OWNER" "$OWNER_PW" < "$WORK/definer-build.sql" 2>&1)
  if [[ "$out" == *"ERROR 1419"* && "$out" == *"log_bin_trust_function_creators"* ]]; then
    pass "binary log on and log_bin_trust_function_creators = 0: install fails with error 1419 naming the variable"
  else
    fail "install without the trust setting fails with error 1419" "$out"
  fi
  q "DROP DATABASE IF EXISTS partman" >/dev/null 2>&1
else
  pass "# SKIP server already trusts function creators or has no binary log"
fi
cleanup_trust() { q "SET GLOBAL log_bin_trust_function_creators = $TRUST_WAS" >/dev/null 2>&1; }
trap 'cleanup_trust; cleanup' EXIT
q "SET GLOBAL log_bin_trust_function_creators = 1"
if out=$(mysql_as "$OWNER" "$OWNER_PW" < "$WORK/definer-build.sql" 2>&1); then pass "install as the owner, schema partman created by it"; else fail "install as the owner" "$out"; fi
if out=$(mysql_as "$OWNER" "$OWNER_PW" < "$WORK/definer-build.sql" 2>&1); then pass "install again as the owner"; else fail "install again as the owner" "$out"; fi
want_def="$OWNER@$OWNER_HOST"
eq "every routine is owned by the account" \
  "$(q "SELECT GROUP_CONCAT(DISTINCT DEFINER) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = 'partman'")" "$want_def"
eq "the views are owned by the account" \
  "$(q "SELECT GROUP_CONCAT(DISTINCT DEFINER) FROM information_schema.VIEWS WHERE TABLE_SCHEMA = 'partman'")" "$want_def"
eq "the event is owned by the account" \
  "$(q "SELECT DEFINER FROM information_schema.EVENTS WHERE EVENT_SCHEMA = 'partman' AND EVENT_NAME = 'run_maintenance_event'")" "$want_def"
eq "part_config is there with its defaults" "$(q "SELECT COUNT(*) FROM partman.part_settings")" "7"

# --- the application user ------------------------------------------------------------------------
q "CREATE USER '$APP'@'$APP_HOST' IDENTIFIED BY '$APP_PW'; GRANT EXECUTE ON partman.* TO '$APP'@'$APP_HOST';
   GRANT SELECT ON partman.status TO '$APP'@'$APP_HOST'; GRANT SELECT ON partman.partitions TO '$APP'@'$APP_HOST'"
eq "the caller holds only EXECUTE and the two views (USAGE line plus three grants)" \
  "$(q "SHOW GRANTS FOR '$APP'@'$APP_HOST'" | grep -c .)" "4"
eq "partman.version() as the caller" "$(app '2026-11-10 12:00:00' 'SELECT partman.version()')" "$(tr -d '[:space:]' < "$ROOT/VERSION")"
eq "the caller cannot read the config table" \
  "$(app '2026-11-10 12:00:00' 'SELECT COUNT(*) FROM partman.part_config' | grep -c 'SELECT command denied')" "1"

for tbl in ev dr kt rs; do
  q "CREATE TABLE t.$tbl (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, payload VARCHAR(32),
       PRIMARY KEY (id, created_at))"
done
T0='2026-11-10 12:00:00'
eq "create_parent as the caller" "$(app "$T0" "CALL partman.create_parent('t.ev', 'created_at', 'time', '1 day', 3); SELECT 'done'")" "done"
eq "create_partition, retention drop" \
  "$(app "$T0" "CALL partman.create_partition('t.dr', 'created_at', '1 day', '{\"premake\": 3, \"retention\": \"2 day\", \"retention_keep_table\": false}'); SELECT 'done'")" "done"
eq "create_partition, keep_table in the same schema" \
  "$(app "$T0" "CALL partman.create_partition('t.kt', 'created_at', '1 day', '{\"premake\": 3, \"retention\": \"2 day\", \"retention_keep_table\": true}'); SELECT 'done'")" "done"
eq "create_partition, keep_table into a retention schema" \
  "$(app "$T0" "CALL partman.create_partition('t.rs', 'created_at', '1 day', '{\"premake\": 3, \"retention\": \"2 day\", \"retention_schema\": \"t_archive\"}'); SELECT 'done'")" "done"
eq "the new layout" "$(parts t kt)" "p20261110,p20261111,p20261112,p20261113,pmax"
for tbl in dr kt rs; do
  q "INSERT INTO t.$tbl (created_at) VALUES ('2026-11-10 08:00:00'), ('2026-11-10 09:00:00'), ('2026-11-11 08:00:00'), ('2026-11-13 08:00:00')"
done

T1='2026-11-13 12:00:00'
eq "run_maintenance as the caller" "$(app "$T1" "CALL partman.run_maintenance(); SELECT 'done'")" "done"
eq "retention drop: partition and rows gone, nothing kept" "$(parts t dr)" "p20261111,p20261112,p20261113,p20261114,p20261115,p20261116,pmax"
eq "retention drop: no archive table" "$(q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_NAME LIKE 'dr\\_p%'")" "0"
eq "keep_table, same schema: archive holds the rows" "$(q "SELECT COUNT(*) FROM t.kt_p20261110")" "2"
eq "keep_table, same schema: partition removed" "$(parts t kt)" "p20261111,p20261112,p20261113,p20261114,p20261115,p20261116,pmax"
eq "keep_table, retention schema: archive holds the rows" "$(q "SELECT COUNT(*) FROM t_archive.rs_p20261110")" "2"
eq "premake ran, from the clock"  "$(parts t ev)" "p20261110,p20261111,p20261112,p20261113,p20261114,p20261115,p20261116,pmax"
eq "no error and no alert in part_log" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status IN ('error', 'alert')")" "0"

eq "show_partitions as the caller" "$(app "$T1" "CALL partman.show_partitions('t.kt', NULL)" | wc -l | tr -d ' ')" "7"
eq "check_default as the caller" "$(app "$T1" "CALL partman.check_default(1)" | wc -l | tr -d ' ')" "0"
# information_schema inside a view is filtered by the privileges of the caller, not of the definer, so the
# views list partitions only for tables the caller can read (the show_* procedures do not have that limit).
q "GRANT SELECT ON t.* TO '$APP'@'$APP_HOST'"
eq "view status, through the views" "$(app "$T1" "SELECT GROUP_CONCAT(partitions ORDER BY table_name) FROM partman.status")" "7,8,7,7"
eq "view partitions, through the views" "$(app "$T1" "SELECT COUNT(*) FROM partman.partitions WHERE table_name = 'kt'")" "7"
q "REVOKE SELECT ON t.* FROM '$APP'@'$APP_HOST'"
dry=$(app '2026-11-16 12:00:00' "CALL partman.run_maintenance_table('t.kt', NULL, TRUE)")
if [[ "$dry" == *"ALTER TABLE"* && "$(parts t kt)" == "p20261111,p20261112,p20261113,p20261114,p20261115,p20261116,pmax" ]]; then
  pass "dry run: the plan has ALTER statements and the table is unchanged"
else
  fail "dry run: the plan has ALTER statements and the table is unchanged" "$dry"
fi
app '2026-11-16 12:00:00' "CALL partman.run_maintenance_table('t.kt', 1, FALSE)" >/dev/null
eq "run_maintenance_table with ANALYZE" \
  "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'kt' AND action = 'analyze' AND status = 'ok'")" "1"
eq "drop_partition_time, keep into the retention schema" \
  "$(app '2026-11-16 12:00:00' "CALL partman.drop_partition_time('t.ev', '1 day', 1, 't_archive', FALSE); SELECT 'done'")" "done"
eq "drop_partition_time archived the five expired partitions" \
  "$(q "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't_archive' AND TABLE_NAME LIKE 'ev\_p%'")" "5"

# --- the staged drain sees the triggers of the table: information_schema shows them only with TRIGGER ----
drain_tg() {   # drain_tg TIMESTAMP TABLE: a table with a row in pmax and triggers, drained with method stage
  q "CREATE TABLE t.$2 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))"
  app "$1" "CALL partman.create_partition('t.$2', 'created_at', '1 day', NULL)" >/dev/null
  q "INSERT INTO t.$2 (created_at) VALUES ('2027-06-01 08:00:00');
     CREATE TABLE t.${2}_audit (op CHAR(3));
     CREATE TRIGGER t.${2}_ai AFTER INSERT ON t.$2 FOR EACH ROW INSERT INTO t.${2}_audit VALUES ('ins');
     CREATE TRIGGER t.${2}_ad AFTER DELETE ON t.$2 FOR EACH ROW INSERT INTO t.${2}_audit VALUES ('del')"
  app "$1" "CALL partman.partition_data_proc('t.$2', NULL, '{\"method\": \"stage\"}')"
}
drop_tg() { q "DROP TABLE t.$1, t.${1}_audit; DELETE FROM partman.part_config WHERE table_name = '$1'"; }
out=$(drain_tg '2026-11-16 12:00:00' tg)
if [[ "$out" == *"partman: the table has triggers"* ]]; then pass "staged drain refused: the owner sees the triggers"; else fail "staged drain refused: the owner sees the triggers" "$out"; fi
eq "no trigger fired" "$(q "SELECT COUNT(*) FROM t.tg_audit")" "0"
drop_tg tg

# --- the long-transaction pre-check needs PROCESS and two performance_schema tables ---------------
ps_on=$(q "SELECT @@performance_schema")
q "UPDATE partman.part_config SET long_trx_threshold = 2, lock_wait_timeout = 1, lock_retries = 0 WHERE table_name = 'ev'"
# The pre-check needs the wait/lock/metadata/sql/mdl instrument (MariaDB ships it off; tests/run.sh turns it on).
mdl_on=$(q "SELECT COALESCE(MAX(ENABLED), 'NO') FROM performance_schema.setup_instruments WHERE NAME = 'wait/lock/metadata/sql/mdl'" 2>/dev/null)
if [[ "$ps_on" == "1" && "$mdl_on" != "YES" ]]; then ps_on=0; fi
ps_why="performance_schema is off or the mdl instrument is off"
if [[ "$ps_on" == "1" ]]; then
  q "BEGIN; SELECT COUNT(*) FROM t.ev; DO SLEEP(14); COMMIT;" >/dev/null 2>&1 &
  holder=$!
  sleep 6
  app '2026-11-20 12:00:00' "CALL partman.run_maintenance_table('t.ev', NULL, FALSE)" >/dev/null
  eq "old transaction seen through PROCESS and performance_schema: table skipped" \
    "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'ev' AND status = 'skipped'")" "1"
  q "REVOKE PROCESS ON *.* FROM $OWNER_ACCT"
  app '2026-11-20 12:00:00' "CALL partman.run_maintenance_table('t.ev', NULL, FALSE)" >/dev/null
  eq "without PROCESS the check is silent: not skipped again" \
    "$(q "SELECT COUNT(*) FROM partman.part_log WHERE table_name = 'ev' AND status = 'skipped'")" "1"
  q "GRANT PROCESS ON *.* TO $OWNER_ACCT"
  wait "$holder"
else
  skip "old transaction seen through PROCESS and performance_schema: table skipped" "$ps_why"
  skip "without PROCESS the check is silent: not skipped again" "$ps_why"
fi

# --- a missing grant: an understandable failure --------------------------------------------------
q "REVOKE ALTER ON *.* FROM $OWNER_ACCT"
layout_before=$(parts t ev)
app '2026-11-30 12:00:00' "CALL partman.run_maintenance_table('t.ev', NULL, FALSE); SELECT 'returned'" > "$WORK/denied.out"
eq "maintenance without ALTER does not raise" "$(tail -n 1 "$WORK/denied.out")" "returned"
msg=$(q "SELECT message FROM partman.part_log WHERE table_name = 'ev' AND status = 'error' ORDER BY id DESC LIMIT 1")
if [[ "$msg" == *"ALTER command denied to user '$OWNER'@'$OWNER_HOST'"* && "$msg" == *"errno 1142"* ]]; then
  pass "the error names the missing privilege and the account"
else
  fail "the error names the missing privilege and the account" "have: $msg"
fi
eq "maintenance_last_run is NULL for monitoring" \
  "$(q "SELECT maintenance_last_run IS NULL FROM partman.part_config WHERE table_name = 'ev'")" "1"
eq "the table is unchanged" "$(parts t ev)" "$layout_before"
out=$(app '2026-11-30 12:00:00' "CALL partman.create_partition('t.dr2', 'created_at', '1 day', NULL)")
eq "a table the account cannot see is refused by name" "$(grep -c 'partman: ' <<< "$out")" "1"
q "GRANT ALTER ON *.* TO $OWNER_ACCT"
app '2026-11-30 12:00:00' "CALL partman.run_maintenance_table('t.ev', 0, FALSE)" >/dev/null
eq "after the GRANT maintenance catches up" "$(parts t ev | grep -c 'p20261130')" "1"

# --- the variant: grants per schema --------------------------------------------------------------
q "REVOKE SELECT, INSERT, DELETE, ALTER, CREATE, DROP, INDEX, TRIGGER ON *.* FROM $OWNER_ACCT;
   GRANT SELECT, INSERT, DELETE, ALTER, CREATE, DROP, INDEX, TRIGGER ON \`t\`.* TO $OWNER_ACCT;
   GRANT SELECT, INSERT, DELETE, ALTER, CREATE, DROP, INDEX, TRIGGER ON \`t_archive\`.* TO $OWNER_ACCT"
q "CREATE DATABASE u; CREATE TABLE u.x (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))"
eq "per-schema: a schema without a grant is refused" \
  "$(app '2026-11-30 12:00:00' "CALL partman.create_partition('u.x', 'created_at', '1 day', NULL)" | grep -c 'partman: ')" "1"
q "CREATE TABLE t.ev2 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))"
eq "per-schema: managed schema, create_partition" \
  "$(app '2026-11-30 12:00:00' "CALL partman.create_partition('t.ev2', 'created_at', '1 day', '{\"retention\": \"2 day\", \"retention_schema\": \"t_archive\"}'); SELECT 'done'")" "done"
q "INSERT INTO t.ev2 (created_at) VALUES ('2026-11-30 08:00:00')"
app '2026-12-05 12:00:00' "CALL partman.run_maintenance()" >/dev/null
eq "per-schema: retention into the archive schema" "$(q "SELECT COUNT(*) FROM t_archive.ev2_p20261130")" "1"
eq "per-schema: no new error from that run" \
  "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error' AND table_name = 'ev2'")" "0"
eq "per-schema: staged drain refused on a table with triggers" \
  "$(drain_tg '2026-12-05 12:00:00' tg2 | grep -c 'partman: the table has triggers')" "1"
drop_tg tg2
tap_finish
