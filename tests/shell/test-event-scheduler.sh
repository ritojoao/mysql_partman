#!/usr/bin/env bash
# The installed event runs run_maintenance(): with event_scheduler ON the event is set to run every second,
# and within 30 s maintenance_last_run is set, the premake partitions exist and ANALYZE ran (its result
# set must not upset the event). The schedule and the scheduler state are restored, also on failure.
# Usage: test-event-scheduler.sh <container>   (PW in the environment)
C="${1:?usage: test-event-scheduler.sh <container>}"
source "$(dirname "$0")/../lib.sh"

EVENT="partman.run_maintenance_event"
orig_sched=$(q "SELECT CONCAT(INTERVAL_VALUE, ' ', INTERVAL_FIELD) FROM information_schema.EVENTS
                 WHERE EVENT_SCHEMA = 'partman' AND EVENT_NAME = 'run_maintenance_event'")
orig_scheduler=$(q "SELECT @@global.event_scheduler")
orig_status=$(q "SELECT STATUS FROM information_schema.EVENTS
                  WHERE EVENT_SCHEMA = 'partman' AND EVENT_NAME = 'run_maintenance_event'")

restore() {
  q "ALTER EVENT $EVENT ON SCHEDULE EVERY ${orig_sched:-1 HOUR}" >/dev/null 2>&1
  q "ALTER EVENT $EVENT $([[ "$orig_status" == ENABLED ]] && echo ENABLE || echo DISABLE)" >/dev/null 2>&1
  if [[ "$orig_scheduler" != "ON" ]]; then q "SET GLOBAL event_scheduler = $orig_scheduler" >/dev/null 2>&1; fi
}
trap restore EXIT

tap_plan 17
[[ "$orig_scheduler" == "ON" ]] || q "SET GLOBAL event_scheduler = ON"
eq "event_scheduler is ON" "$(q 'SELECT @@global.event_scheduler')" "ON"
eq "event is installed and enabled" "$orig_status" "ENABLED"
eq "event runs every hour" "$orig_sched" "1 HOUR"

start=$(q "SELECT DATE_FORMAT(CURDATE() - INTERVAL 3 DAY, '%Y-%m-%d')")
q "CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))"
do_sql "create_partition three days back" \
  "CALL partman.create_partition('t.ev', 'created_at', '1 day', '{\"premake\": 2, \"start_partition\": \"$start\"}')"
q "UPDATE partman.part_config SET premake = 5 WHERE table_name = 'ev'"
q "UPDATE partman.part_settings SET value = 'on' WHERE name = 'analyze'"
want=$(q "SELECT DATE_FORMAT(CURDATE() + INTERVAL 5 DAY, 'p%Y%m%d')")
eq "premake partition does not exist yet" "$(q "SELECT COUNT(*) FROM information_schema.PARTITIONS
                                                 WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'ev' AND PARTITION_NAME = '$want'")" "0"
eq "never maintained" "$(q "SELECT maintenance_last_run IS NULL FROM partman.part_config WHERE table_name = 'ev'")" "1"

do_sql "event every second" "ALTER EVENT $EVENT ON SCHEDULE EVERY 1 SECOND"
t0=$SECONDS
done_=0
while (( SECONDS - t0 < 30 )); do
  n=$(q "SELECT COUNT(*) FROM partman.part_config c JOIN information_schema.PARTITIONS p
          ON p.TABLE_SCHEMA = c.table_schema AND p.TABLE_NAME = c.table_name AND p.PARTITION_NAME = '$want'
         WHERE c.table_name = 'ev' AND c.maintenance_last_run IS NOT NULL")
  if [[ "$n" == "1" ]]; then done_=1; break; fi
  sleep 1
done
if (( done_ )); then pass "the event ran maintenance in $((SECONDS - t0)) s"; else fail "the event ran maintenance within 30 s"; fi
eq "maintenance_last_run is set" "$(q "SELECT maintenance_last_run IS NOT NULL FROM partman.part_config WHERE table_name = 'ev'")" "1"
eq "premake partitions exist" "$(q "SELECT COUNT(*) FROM information_schema.PARTITIONS
                                     WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'ev' AND PARTITION_NAME IS NOT NULL")" "10"
eq "premake logged under a run id" "$(q "SELECT COUNT(*) > 0 FROM partman.part_log
                                          WHERE table_name = 'ev' AND action = 'premake' AND status = 'ok' AND run_id IS NOT NULL")" "1"
eq "ANALYZE ran from the event" "$(q "SELECT COUNT(*) > 0 FROM partman.part_log
                                       WHERE table_name = 'ev' AND action = 'analyze' AND status = 'ok'")" "1"
eq "ANALYZE row belongs to a maintenance run" "$(q "SELECT COUNT(*) > 0 FROM partman.part_log
                                       WHERE table_name = 'ev' AND action = 'analyze' AND status = 'ok' AND run_id IS NOT NULL")" "1"
yday=$(q "SELECT DATE_FORMAT(CURDATE() - INTERVAL 1 DAY, 'p%Y%m%d')")
eq "ANALYZE statement names yesterday's partition" "$(q "SELECT COUNT(*) > 0 FROM partman.part_log
                                       WHERE table_name = 'ev' AND action = 'analyze' AND status = 'ok'
                                         AND statement LIKE '% ANALYZE PARTITION %$yday%'")" "1"
eq "no error logged" "$(q "SELECT COUNT(*) FROM partman.part_log WHERE status = 'error'")" "0"

restore
eq "event schedule restored" "$(q "SELECT CONCAT(INTERVAL_VALUE, ' ', INTERVAL_FIELD) FROM information_schema.EVENTS
                                     WHERE EVENT_SCHEMA = 'partman' AND EVENT_NAME = 'run_maintenance_event'")" "$orig_sched"
eq "event_scheduler restored" "$(q 'SELECT @@global.event_scheduler')" "$orig_scheduler"
tap_finish
