-- PENDING: no embedded alert when the event scheduler is off
-- The only way to learn that maintenance stopped because @@event_scheduler is OFF (or the event is disabled) is
-- to query the server variable yourself (docs/monitoring.md). A DBA expects partman.status (or one partman view or
-- routine) to carry that state, so a single SELECT from partman feeds the alert: a column such as event_scheduler /
-- scheduler_on / event_status next to seconds_since_last_run. Expected: such a column or routine exists; today
-- neither a status column nor a routine does.
-- Source: gaps-tools-issues.md C13 (event scheduler off, check @@event_scheduler) and Top 15 item 12 (visibility).
CALL tap.plan(1);
CALL tap.query_is('SELECT (SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = ''partman'' AND TABLE_NAME = ''status'' AND COLUMN_NAME IN (''event_scheduler'', ''scheduler_on'', ''scheduler_state'', ''event_status''))
                   + (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = ''partman'' AND ROUTINE_NAME IN (''check_scheduler'', ''maintenance_health'')) > 0',
                  '1', 'partman exposes the event scheduler / event state (status column or routine)');
CALL tap.finish();
