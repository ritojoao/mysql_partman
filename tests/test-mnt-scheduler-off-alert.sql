-- pins: partman.status carries the event scheduler state (column event_scheduler)
-- Source: gaps-tools-issues.md C13 (event scheduler off, check @@event_scheduler) and Top 15 item 12 (visibility).
CALL tap.plan(1);
CALL tap.query_is('SELECT (SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = ''partman'' AND TABLE_NAME = ''status'' AND COLUMN_NAME IN (''event_scheduler'', ''scheduler_on'', ''scheduler_state'', ''event_status''))
                   + (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = ''partman'' AND ROUTINE_NAME IN (''check_scheduler'', ''maintenance_health'')) > 0',
                  '1', 'partman exposes the event scheduler / event state (status column or routine)');
CALL tap.finish();
