-- What a DBA can see without reading the catalog: partman.partitions (one row per partition with bounds and row
-- estimates), partman.status (one row per table: partitions, premade, rows waiting in pmax, oldest and newest,
-- last maintenance run and its worst status, alerts), show_partitions (adds is_current). A maintenance that stops
-- (event scheduler off) is visible through seconds_since_last_run; no embedded alert for it: see tests/pending/.
CALL tap.plan(30);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.vis (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.vis', 'c', '1 day', '{"premake": 3}');
INSERT INTO t.vis (c) VALUES ('2026-11-10 01:00:00'), ('2026-11-10 02:00:00'), ('2026-11-10 03:00:00'), ('2026-11-11 01:00:00');
-- the scheduler stalled: the date moved on, nothing premade, rows begin to reach pmax
INSERT INTO t.vis (c) VALUES ('2026-11-20 01:00:00'), ('2026-11-21 01:00:00');
ANALYZE TABLE t.vis;
CALL tap.query_is('SELECT COUNT(*) FROM t.vis PARTITION (pmax)', '2', 'setup: two rows in pmax');

-- partman.partitions
CALL tap.query_is('SELECT COUNT(*) FROM partman.partitions WHERE table_name = ''vis''', '5', 'partitions: p20261110 ... p20261113 and pmax');
CALL tap.query_is('SELECT CONCAT_WS(''|'', lower_bound, upper_bound) FROM partman.partitions WHERE table_name = ''vis'' AND partition_name = ''p20261111''', '2026-11-11 00:00:00|2026-11-12 00:00:00', 'a middle partition shows both bounds');
CALL tap.query_is('SELECT lower_bound IS NULL FROM partman.partitions WHERE table_name = ''vis'' AND partition_name = ''p20261110''', '1', 'the first partition has no lower bound');
CALL tap.query_is('SELECT CONCAT_WS(''|'', is_pmax, upper_bound IS NULL, lower_bound) FROM partman.partitions WHERE table_name = ''vis'' AND partition_name = ''pmax''', '1|1|2026-11-14 00:00:00', 'pmax: is_pmax, no upper bound, lower bound is the end of the last partition');
CALL tap.query_is('SELECT table_rows > 0 FROM partman.partitions WHERE table_name = ''vis'' AND partition_name = ''p20261110''', '1', 'rows per partition: p20261110 holds rows');
CALL tap.query_is('SELECT table_rows > 0 FROM partman.partitions WHERE table_name = ''vis'' AND partition_name = ''pmax''', '1', 'rows per partition: pmax holds rows');
CALL tap.query_is('SELECT table_rows FROM partman.partitions WHERE table_name = ''vis'' AND partition_name = ''p20261113''', '0', 'an empty partition shows 0');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partitions WHERE table_name = ''vis'' AND data_bytes IS NOT NULL AND index_bytes IS NOT NULL', '5', 'data and index bytes on every row');

-- partman.status before any maintenance run
CALL tap.query_is('SELECT CONCAT_WS(''|'', `partitions`, premade, premake, oldest_partition, newest_partition) FROM partman.status WHERE table_name = ''vis''', '5|3|3|p20261110|p20261113', 'status: counts, premade, oldest and newest partition');
CALL tap.query_is('SELECT pmax_rows_estimate > 0 FROM partman.status WHERE table_name = ''vis''', '1', 'status: rows waiting in pmax');
CALL tap.query_is('SELECT CONCAT_WS(''|'', maintenance_last_run IS NULL, seconds_since_last_run IS NULL, last_status IS NULL) FROM partman.status WHERE table_name = ''vis''', '1|1|1', 'status: never maintained shows NULL for last run, age and last status');
CALL tap.query_is('SELECT partitions_left FROM partman.status WHERE table_name = ''vis''', '8187', 'status: distance to the 8192 partition limit');

-- the time moves on and the event never runs: premade runs out
CALL tap.set_now('2026-11-12 12:00:00');
CALL tap.query_is('SELECT premade FROM partman.status WHERE table_name = ''vis''', '1', 'status: premade shrinks as time passes without maintenance (p20261113 only)');
CALL tap.set_now('2026-11-14 12:00:00');
CALL tap.query_is('SELECT premade FROM partman.status WHERE table_name = ''vis''', '0', 'status: premade 0 once the last partition is behind now');

-- after a maintenance run
CALL partman.run_maintenance();
CALL tap.query_is('SELECT CONCAT_WS(''|'', `partitions`, premade, newest_partition, last_status) FROM partman.status WHERE table_name = ''vis''', '13|7|p20261121|alert', 'status after the run: the late rows in pmax made it cover up to 2026-11-21, last_status is alert');
CALL tap.query_is('SELECT maintenance_last_run IS NOT NULL AND seconds_since_last_run >= 0 AND seconds_since_last_run < 600 FROM partman.status WHERE table_name = ''vis''', '1', 'status: last run recorded and recent');
CALL tap.query_is('SELECT CONCAT_WS(''|'', errors_24h, alerts_24h) FROM partman.status WHERE table_name = ''vis''', '0|1', 'status: no error, one alert (check_pmax: rows were waiting in pmax)');
-- the run reorganizes pmax: the late rows land in the new partitions
CALL tap.query_is('SELECT COUNT(*) FROM t.vis PARTITION (pmax)', '0', 'the REORGANIZE of pmax moved the late rows into the new partitions');
CALL tap.query_is('SELECT pmax_rows_estimate FROM partman.status WHERE table_name = ''vis''', '0', 'status: pmax estimate back to 0');

-- show_partitions: same rows plus is_current
CALL tap.query_is('SELECT COUNT(*) FROM partman.partitions WHERE table_name = ''vis''', '13', 'partitions: thirteen rows now');
CALL tap.query_is('SELECT GROUP_CONCAT(partition_name ORDER BY `position`) FROM partman.partitions WHERE table_name = ''vis'' AND lower_bound IS NOT NULL AND lower_bound <= ''2026-11-14 12:00:00'' AND (upper_bound > ''2026-11-14 12:00:00'' OR upper_bound IS NULL)', 'p20261114', 'the partition holding now is found by its bounds');

-- a failure shows in the status view
UPDATE partman.part_config SET partition_interval = 'garbage' WHERE table_name = 'vis';
CALL tap.set_now('2026-11-15 12:00:00');
CALL partman.run_maintenance();
CALL tap.query_is('SELECT CONCAT_WS(''|'', last_status, errors_24h) FROM partman.status WHERE table_name = ''vis''', 'error|1', 'status: the failed run shows as error');
UPDATE partman.part_config SET partition_interval = '1 day' WHERE table_name = 'vis';

-- an id table: premade counts after the last partition holding rows
CREATE TABLE t.visid (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.visid', 'id', '100', '{"premake": 2}');
INSERT INTO t.visid VALUES (5), (150);
CALL partman.run_maintenance_table('t.visid', NULL, 0);
ANALYZE TABLE t.visid;
CALL tap.query_is('SELECT CONCAT_WS(''|'', premade, newest_partition) FROM partman.status WHERE table_name = ''visid''', '2|p300', 'id table status: premade after the last partition with rows');
CALL tap.query_is('SELECT CONCAT_WS(''|'', lower_bound, upper_bound) FROM partman.partitions WHERE table_name = ''visid'' AND partition_name = ''p100''', '100|200', 'id table: bounds are integers without quotes');

-- the way to see whether the scheduler runs: the server variable and the event (monitoring.md)
CALL tap.query_is('SELECT @@event_scheduler IN (''ON'', ''OFF'', ''DISABLED'')', '1', 'the server variable event_scheduler can be read');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.EVENTS WHERE EVENT_SCHEMA = ''partman'' AND EVENT_NAME = ''run_maintenance_event''', '1', 'the maintenance event exists');
CALL tap.query_is('SELECT STATUS FROM information_schema.EVENTS WHERE EVENT_SCHEMA = ''partman'' AND EVENT_NAME = ''run_maintenance_event''', 'ENABLED', 'and is enabled');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = ''partman'' AND TABLE_NAME = ''status'' AND COLUMN_NAME IN (''seconds_since_last_run'', ''maintenance_last_run'', ''last_status'')', '3', 'the status view carries what a stalled-maintenance alert needs');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''maintenance'' AND message LIKE ''%event_scheduler%''', '0', 'nothing in the log claims to know the scheduler state (no embedded alert, see tests/pending)');
CALL tap.finish();
