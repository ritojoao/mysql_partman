-- Objects installed by dist/mysql_partman--<version>.sql.
-- Reinstall idempotency is checked by tests/run.sh (it installs twice).
CALL tap.plan(4);

CALL tap.query_is('SELECT GROUP_CONCAT(CONCAT(EVENT_NAME, '' '', INTERVAL_VALUE, '' '', INTERVAL_FIELD) ORDER BY EVENT_NAME SEPARATOR '', '')
                     FROM information_schema.EVENTS WHERE EVENT_SCHEMA = ''partman''',
                  'partition_data_async_event 1 MINUTE, run_maintenance_event 1 HOUR', 'events installed');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = ''partman''',
                  '113', 'routines');
CALL tap.query_is('SELECT partman.version()', '1.1.0', 'version');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_settings', '7', 'settings seeded');

CALL tap.finish();
