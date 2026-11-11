#!/usr/bin/env bash
# Maintenance does nothing on a read-only server (read_only and super_read_only) while skip_read_only is on.
# SET GLOBAL is fine in a test; the trap puts the server back, also on failure.
# Usage: test-read-only.sh <container>   (PW in the environment)
C="${1:?usage: test-read-only.sh <container>}"
source "$(dirname "$0")/../lib.sh"

MARIA=0
is_mariadb && MARIA=1
# MariaDB has no super_read_only: SUPER (or READ ONLY ADMIN) accounts bypass read_only there.
restore() {
  if (( MARIA )); then q "SET GLOBAL read_only = 0" >/dev/null 2>&1
  else q "SET GLOBAL super_read_only = 0; SET GLOBAL read_only = 0" >/dev/null 2>&1; fi
}
trap restore EXIT
skipped() { q "SELECT COUNT(*) FROM partman.part_log WHERE action = 'maintenance' AND status = 'skipped'"; }
logrows() { q "SELECT COUNT(*) FROM partman.part_log"; }

tap_plan 22
q "CREATE TABLE t.ro (id INT NOT NULL PRIMARY KEY)"
do_sql "create_parent" "CALL partman.create_parent('t.ro', 'id', 'id', '10', 1)"
q "UPDATE partman.part_config SET premake = 3 WHERE table_name = 'ro'"
base=$(logrows)
eq "skip_read_only defaults to on" "$(q "SELECT value FROM partman.part_settings WHERE name = 'skip_read_only'")" "on"

# read_only = 1: root keeps SUPER and could write, so the skip is the setting's doing
q "SET GLOBAL read_only = 1"
eq "server is read only" "$(q 'SELECT @@global.read_only')" "1"
do_sql "run_maintenance" "CALL partman.run_maintenance()"
eq "layout unchanged" "$(parts t ro)" "p0,p10,pmax"
eq "one skipped row" "$(skipped)" "1"
do_sql "run_maintenance_proc" "CALL partman.run_maintenance_proc(NULL, NULL)"
do_sql "run_maintenance_table" "CALL partman.run_maintenance_table('t.ro', NULL, FALSE)"
eq "one skipped row per call" "$(skipped)" "3"
eq "layout still unchanged" "$(parts t ro)" "p0,p10,pmax"
eq "nothing else logged" "$(logrows)" "$((base + 3))"
eq "no maintenance_last_run" "$(q "SELECT maintenance_last_run IS NULL FROM partman.part_config WHERE table_name = 'ro'")" "1"

# setting off: maintenance proceeds
q "UPDATE partman.part_settings SET value = 'off' WHERE name = 'skip_read_only'"
do_sql "run_maintenance with skip_read_only off" "CALL partman.run_maintenance()"
eq "layout applied" "$(parts t ro)" "p0,p10,p20,p30,pmax"
eq "no new skipped row" "$(skipped)" "3"
q "UPDATE partman.part_settings SET value = 'on' WHERE name = 'skip_read_only'"
restore

# super_read_only: not even part_log can be written; the call still returns without error
q "UPDATE partman.part_config SET premake = 5 WHERE table_name = 'ro'"
before=$(logrows)
if (( MARIA )); then
  for d in "server is super read only" "run_maintenance on super_read_only" "layout unchanged on super_read_only" "nothing could be logged"; do
    skip "$d" "mariadb: no super_read_only variable"
  done
else
  q "SET GLOBAL super_read_only = 1"
  eq "server is super read only" "$(q 'SELECT @@global.super_read_only')" "1"
  do_sql "run_maintenance on super_read_only" "CALL partman.run_maintenance()"
  eq "layout unchanged on super_read_only" "$(parts t ro)" "p0,p10,p20,p30,pmax"
  eq "nothing could be logged" "$(logrows)" "$before"
fi
restore

do_sql "run_maintenance after the server is writable again" "CALL partman.run_maintenance()"
eq "layout applied" "$(parts t ro)" "p0,p10,p20,p30,p40,p50,pmax"
if (( MARIA )); then eq "server is writable" "$(q 'SELECT @@global.read_only')" "0"
else eq "server is writable" "$(q 'SELECT @@global.read_only + @@global.super_read_only')" "0"; fi
tap_finish
