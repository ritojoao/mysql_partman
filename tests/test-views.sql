-- views partman.partitions and partman.status
CALL tap.plan(28);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
INSERT INTO t.events (created_at) VALUES ('2026-11-10 08:00:00'), ('2026-11-11 09:00:00'), ('2026-11-11 10:00:00');
CREATE TABLE t.o (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.o', 'id', '1000', '{"premake": 2, "offset_id": 1}');
INSERT INTO t.o (id) VALUES (1500), (1600), (2500);
ANALYZE TABLE t.events, t.o;

-- partitions
CALL tap.query_is('SELECT COUNT(*) FROM partman.partitions', '9', 'every partition of every managed table');
CALL tap.query_is('SELECT GROUP_CONCAT(partition_name ORDER BY `position`) FROM partman.partitions WHERE table_name = ''events''',
                  'p20261110,p20261111,p20261112,p20261113,pmax', 'time table in order');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.partitions WHERE table_name = ''events'' AND partition_name = ''p20261111''',
                  '2026-11-11 00:00:00 / 2026-11-12 00:00:00', 'time bounds as text');
CALL tap.query_is('SELECT lower_bound IS NULL FROM partman.partitions WHERE table_name = ''events'' AND `position` = 1', '1', 'first partition: no lower bound');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', is_pmax, '' / '', upper_bound IS NULL) FROM partman.partitions WHERE table_name = ''events'' AND partition_name = ''pmax''',
                  '2026-11-14 00:00:00 / 1 / 1', 'pmax: no upper bound, flagged');
CALL tap.query_is('SELECT SUM(is_pmax) FROM partman.partitions WHERE table_name = ''events''', '1', 'only pmax flagged');
CALL tap.query_is('SELECT GROUP_CONCAT(CONCAT(partition_name, ''='', COALESCE(lower_bound, ''-''), ''..'', COALESCE(upper_bound, ''-''))
                                       ORDER BY `position` SEPARATOR '' '') FROM partman.partitions WHERE table_name = ''o''',
                  'p1=-..1001 p1001=1001..2001 p2001=2001..3001 pmax=3001..-', 'id bounds as integers');
CALL tap.query_is('SELECT GROUP_CONCAT(table_rows ORDER BY `position`) FROM partman.partitions WHERE table_name = ''events''',
                  '1,2,0,0,0', 'row estimates');
CALL tap.query_is('SELECT MIN(data_bytes) > 0 FROM partman.partitions', '1', 'data bytes reported');

-- status, before any maintenance
CALL tap.query_is('SELECT COUNT(*) FROM partman.status', '2', 'one row per managed table');
CALL tap.query_is('SELECT CONCAT(`partitions`, '' '', premade, '' '', premake, '' '', partitions_left) FROM partman.status WHERE table_name = ''events''',
                  '5 3 3 8187', 'time table: partitions, premade, premake, partitions_left');
CALL tap.query_is('SELECT CONCAT(oldest_partition, '' '', newest_partition) FROM partman.status WHERE table_name = ''events''',
                  'p20261110 p20261113', 'oldest and newest (pmax not counted)');
CALL tap.query_is('SELECT CONCAT(`partitions`, '' '', premade, '' '', oldest_partition, '' '', newest_partition) FROM partman.status WHERE table_name = ''o''',
                  '4 0 p1 p2001', 'id table: premade counts the partitions after the last one with rows (none: rows in p2001)');
DELETE FROM t.o WHERE id = 2500;
ANALYZE TABLE t.o;
CALL tap.query_is('SELECT premade FROM partman.status WHERE table_name = ''o''', '1', 'id table: one partition after the last one with rows');
CALL tap.query_is('SELECT CONCAT(COALESCE(maintenance_last_run, ''-''), '' '', COALESCE(seconds_since_last_run, ''-''), '' '', COALESCE(last_status, ''-''), '' '', errors_24h, '' '', alerts_24h)
                     FROM partman.status WHERE table_name = ''events''', '- - - 0 0', 'never ran: nothing to report');
CALL tap.query_is('SELECT COALESCE(pmax_rows_estimate, 0) FROM partman.status WHERE table_name = ''events''', '0', 'pmax empty');

-- after maintenance
CALL tap.set_now('2026-11-12 12:00:00');
CALL partman.run_maintenance();
CALL tap.query_is('SELECT CONCAT(`partitions`, '' '', premade) FROM partman.status WHERE table_name = ''events''', '7 3', 'partitions premade by maintenance');
CALL tap.query_is('SELECT CONCAT(maintenance_last_run, '' '', seconds_since_last_run, '' '', last_status) FROM partman.status WHERE table_name = ''events''',
                  '2026-11-12 12:00:00 0 ok', 'last run and its worst status');
CALL tap.set_now('2026-11-12 12:10:00');
CALL tap.query_is('SELECT seconds_since_last_run FROM partman.status WHERE table_name = ''events''', '600', 'seconds since the last run follow the clock');

-- an alert: more rows in pmax than maintenance repairs by itself
UPDATE partman.part_config SET pmax_repair_max_rows = 1 WHERE table_name = 'events';
INSERT INTO t.events (created_at) VALUES ('2026-12-20 10:00:00'), ('2026-12-21 10:00:00');
ANALYZE TABLE t.events;
CALL partman.run_maintenance();
CALL tap.query_is('SELECT CONCAT(last_status, '' '', errors_24h, '' '', alerts_24h) FROM partman.status WHERE table_name = ''events''',
                  'alert 0 1', 'alert shows in last_status and alerts_24h');
CALL tap.query_is('SELECT pmax_rows_estimate FROM partman.status WHERE table_name = ''events''', '2', 'pmax estimate');
CALL tap.query_is('SELECT last_status FROM partman.status WHERE table_name = ''o''', 'ok', 'other table unaffected');

-- an error row in the latest run: the worst status wins
INSERT INTO partman.part_log (config_id, table_schema, table_name, action, status, message, run_id)
  SELECT id, table_schema, table_name, 'retention', 'error', 'test', 999 FROM partman.part_config WHERE table_name = 'o';
CALL tap.query_is('SELECT CONCAT(last_status, '' '', errors_24h) FROM partman.status WHERE table_name = ''o''', 'error 1', 'errors counted, worst status wins');
CALL tap.set_now('2026-11-14 12:10:00');
CALL tap.query_is('SELECT CONCAT(errors_24h, '' '', alerts_24h) FROM partman.status WHERE table_name = ''events''', '0 0', 'log rows older than 24 hours are not counted');

-- a run that only skipped the table (long transaction, unfinished copy): last_status is skipped, not NULL
INSERT INTO partman.part_log (config_id, table_schema, table_name, action, status, message, run_id)
  SELECT id, table_schema, table_name, 'maintenance', 'skipped', 'test', 1000 FROM partman.part_config WHERE table_name = 'o';
CALL tap.query_is('SELECT last_status FROM partman.status WHERE table_name = ''o''', 'skipped', 'a run that only logged skipped');
INSERT INTO partman.part_log (config_id, table_schema, table_name, action, status, message, run_id)
  SELECT id, table_schema, table_name, 'maintenance', 'ok', 'test', 1000 FROM partman.part_config WHERE table_name = 'o';
CALL tap.query_is('SELECT last_status FROM partman.status WHERE table_name = ''o''', 'skipped', 'skipped ranks above ok');

-- views follow part_config
CALL partman.config_cleanup('t.o');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status', '1', 'status without the table that is no longer managed');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partitions WHERE table_name = ''o''', '0', 'partitions without it too');

CALL tap.finish();
