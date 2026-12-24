-- A text value in pmax that does not parse must not stop premake on a range_columns_text table: the clock decides.
CALL tap.plan(8);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.tx (ts VARCHAR(19) CHARACTER SET ascii NOT NULL, v INT NULL, KEY (ts));
CALL partman.create_partition('t.tx', 'ts', '1 day', '{"premake": 2, "text_format": "datetime"}');
INSERT INTO t.tx (ts) VALUES ('2026-11-10 08:00:00'), ('zzz');

-- infinite_time_partitions = 1 (default): the clock is the reference, the bad value sits in pmax
CALL tap.set_now('2026-11-12 12:00:00');
CALL partman.run_maintenance();
CALL tap.has_partition('t', 'tx', 'p20261114', 'premake covers the clock with a bad value in pmax');
CALL tap.log_count_is('t.tx', 'maintenance', 'error', 0, 'no error');
CALL tap.log_count_is('t.tx', 'premake', 'ok', 1, 'one premake statement');

-- infinite_time_partitions = 0: MAX(ts) is the bad value, so the clock decides
UPDATE partman.part_config SET infinite_time_partitions = 0 WHERE table_name = 'tx';
CALL tap.set_now('2026-11-15 12:00:00');
CALL partman.run_maintenance();
CALL tap.has_partition('t', 'tx', 'p20261117', 'premake follows the clock when MAX does not parse');
CALL tap.log_count_is('t.tx', 'maintenance', 'error', 0, 'still no error');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''tx'' AND action = ''premake'' AND status = ''alert''
                      AND message = ''MAX(ts) = zzz does not parse; premake follows the clock''', '1', 'and says so');
CALL tap.query_is('SELECT COUNT(*) FROM t.tx', '2', 'no row lost');
CALL tap.query_is('SELECT maintenance_last_run IS NOT NULL FROM partman.part_config WHERE table_name = ''tx''', '1',
                  'the run succeeded');
CALL tap.finish();
