#!/usr/bin/env bash
# The SQL printed in docs/ and examples/ does what the text around it says: the cold-tier UPDATEs, the alert
# query, the cron check and the exporter query of monitoring.md, and the premake query of example 05.
# Usage: test-fix-docs-queries.sh <container>   (PW in the environment)
C="${1:?usage: test-fix-docs-queries.sh <container>}"
source "$(dirname "$0")/../lib.sh"
ROOT="$MPM_TESTS_DIR/.."
MON="$ROOT/docs/monitoring.md"

drop_all() {
  q "DROP SCHEMA IF EXISTS app; DELETE FROM partman.part_config WHERE table_schema = 'app';
     DELETE FROM partman.part_log; UPDATE partman.part_settings SET value = '90' WHERE name = 'log_retention_days'" >/dev/null 2>&1
}
trap drop_all EXIT
drop_all

tap_plan 10
do_sql "set up app.events" "CREATE SCHEMA app;
  CREATE TABLE app.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
  CALL partman.create_partition('app.events', 'created_at', '1 day', '{\"premake\": 4}');
  CALL partman.run_maintenance_table('app.events', 0, 0)"

# every UPDATE of part_config in tiered_storage.md runs
updates="$(awk '/^UPDATE partman.part_config/{f=1} f{print} f && /;[[:space:]]*$/{f=0}' "$ROOT/docs/tiered_storage.md")"
if out=$(q "$updates" 2>&1); then pass "tiered_storage.md UPDATEs run"; else fail "tiered_storage.md UPDATEs run" "$out"; fi
eq "and set the target of app.events" "$(q "SELECT export_target FROM partman.part_config WHERE table_name = 'events'")" \
   "file:///var/lib/mysql-files/archive/app/events"
q "UPDATE partman.part_config SET retention = NULL, export_target = NULL, export_warm_retention = NULL WHERE table_schema = 'app'"

cron="$(sed -n '/^n=\$(mysql/,/")$/p' "$MON" | sed '1d; $s/")$//')"
eq "cron check: healthy is zero" "$(q "$cron")" "0"
q "CALL partman._log((SELECT id FROM partman.part_config WHERE table_name = 'events'), 'premake', 'alert', NULL, 'x')"
eq "cron check: a table alert counts" "$(q "$cron")" "1"

q "DELETE FROM partman.part_log; UPDATE partman.part_settings SET value = 'abc' WHERE name = 'log_retention_days';
   CALL partman.run_maintenance()" >/dev/null
eq "cron check: a row without a table counts" "$(q "$cron")" "1"

alerts="$(awk '/^Errors and alerts of the last day/{s=1; next} s && /^```sql/{f=1; next} f && /^```/{exit} f' "$MON")"
eq "alert query lists the part_log purge alert" "$(q "$alerts" | grep -c 'part_log is not purged')" "1"

global="$(awk '/query_name: partman_global/{s=1; next} s && /query: \|/{f=1; next} f && /^```/{exit} f' "$MON")"
eq "exporter query counts rows without a table" "$(q "${global:-SELECT 'missing'}")" "1"

# example 05: a table with no partition ahead is listed, a healthy table with more partitions is not
do_sql "set up a healthy and a starved table" "
  CREATE TABLE app.big (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
  CALL partman.create_partition('app.big', 'created_at', '1 day', '{\"premake\": 30}')"
query="$(awk '/^-- Tables .*(running out|fewer partitions)/{s=1} s && /^SELECT/{f=1} f{print} f && /;/{exit}' \
         "$ROOT/examples/05-monitoring-queries.sql")"
q "SET @ddl = (SELECT CONCAT('ALTER TABLE app.events DROP PARTITION ', GROUP_CONCAT(PARTITION_NAME))
                 FROM information_schema.PARTITIONS
                WHERE TABLE_SCHEMA = 'app' AND TABLE_NAME = 'events' AND PARTITION_NAME <> 'pmax'
                  AND PARTITION_ORDINAL_POSITION > 1);
   PREPARE s FROM @ddl; EXECUTE s"
eq "example 05 lists only the starved table" "$(q "$query" | awk '$1 == "app" {print $2}' | paste -sd, -)" "events"
tap_finish
