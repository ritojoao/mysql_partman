-- part_log purge: setting log_retention_days, at the end of run_maintenance, run_maintenance_proc and run_maintenance_schema, one bounded DELETE
CALL tap.plan(20);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);

INSERT INTO partman.part_log (action, status, message, logged_at) VALUES
  ('maintenance', 'ok', 'old-100', NOW(3) - INTERVAL 100 DAY),
  ('maintenance', 'ok', 'old-91',  NOW(3) - INTERVAL 91 DAY),
  ('maintenance', 'ok', 'old-89',  NOW(3) - INTERVAL 89 DAY),
  ('maintenance', 'ok', 'old-10',  NOW(3) - INTERVAL 10 DAY);
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE message LIKE ''old-%''', '4', 'four marker rows');
CALL tap.query_is('SELECT value FROM partman.part_settings WHERE name = ''log_retention_days''', '90', 'default is 90 days');

CALL tap.set_now('2026-11-11 00:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run_maintenance');
CALL tap.query_is('SELECT GROUP_CONCAT(message ORDER BY message) FROM partman.part_log WHERE message LIKE ''old-%''',
                  'old-10,old-89', 'rows older than 90 days are gone, the others stay');
CALL tap.query_is('SELECT COUNT(*) > 0 FROM partman.part_log WHERE run_id IS NOT NULL', '1', 'rows of the run itself stay');

-- a run of one table does not purge
INSERT INTO partman.part_log (action, status, message, logged_at) VALUES ('maintenance', 'ok', 'old-200', NOW(3) - INTERVAL 200 DAY);
CALL partman.run_maintenance_table('t.events', NULL, FALSE);
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE message = ''old-200''', '1', 'run_maintenance_table does not purge');

-- log_retention_days = 0 keeps everything
UPDATE partman.part_settings SET value = '0' WHERE name = 'log_retention_days';
CALL partman.run_maintenance();
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE message = ''old-200''', '1', '0 keeps rows forever');

-- run_maintenance_proc purges too; shorter horizon
UPDATE partman.part_settings SET value = '30' WHERE name = 'log_retention_days';
CALL partman.run_maintenance_proc(0, NULL);
CALL tap.query_is('SELECT GROUP_CONCAT(message ORDER BY message) FROM partman.part_log WHERE message LIKE ''old-%''',
                  'old-10', 'run_maintenance_proc purges with 30 days');

-- a dry run purges nothing
INSERT INTO partman.part_log (action, status, message, logged_at) VALUES ('maintenance', 'ok', 'old-40', NOW(3) - INTERVAL 40 DAY);
CALL partman.run_maintenance_table('t.events', NULL, TRUE);
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE message = ''old-40''', '1', 'dry run does not purge');

-- run_maintenance_schema purges too
INSERT INTO partman.part_log (action, status, message, logged_at) VALUES ('maintenance', 'ok', 'old-schema', NOW(3) - INTERVAL 50 DAY);
CALL partman.run_maintenance_schema('t');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE message = ''old-schema''', '0', 'run_maintenance_schema purges');

-- one DELETE of at most 10000 rows per run
CALL tap.set_recursion_depth(20000);
INSERT INTO partman.part_log (action, status, message, logged_at)
  WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 10005)
  SELECT 'maintenance', 'ok', 'bulk', NOW(3) - INTERVAL 300 DAY FROM n;
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE message = ''bulk''', '10005', 'bulk rows inserted');
CALL partman.run_maintenance();
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE message = ''bulk''', '5', 'first run deletes 10000');
CALL partman.run_maintenance();
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE message = ''bulk''', '0', 'second run finishes');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE message = ''old-10''', '1', 'recent rows survive');

-- an invalid value keeps everything and logs one alert
UPDATE partman.part_settings SET value = '-1' WHERE name = 'log_retention_days';
INSERT INTO partman.part_log (action, status, message, logged_at) VALUES ('maintenance', 'ok', 'old-neg', NOW(3) - INTERVAL 400 DAY);
CALL partman.run_maintenance();
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE message = ''old-neg''', '1', 'log_retention_days -1 purges nothing');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''alert'' AND message LIKE ''setting log_retention_days%''', '1', 'log_retention_days -1 logs an alert');

-- a value of 7 or more digits counts as 36500: rows stay, no alert
UPDATE partman.part_settings SET value = '99999999' WHERE name = 'log_retention_days';
INSERT INTO partman.part_log (action, status, message, logged_at) VALUES ('maintenance', 'ok', 'old-huge', NOW(3) - INTERVAL 400 DAY);
CALL partman.run_maintenance();
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE message = ''old-huge''', '1', 'log_retention_days 99999999 counts as 36500, row stays');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''alert'' AND message LIKE ''setting log_retention_days%''', '1', 'log_retention_days 99999999 logs no new alert (only the earlier one)');
UPDATE partman.part_settings SET value = '90' WHERE name = 'log_retention_days';

-- a DELETE that fails does not fail the run and leaves one alert
CREATE TRIGGER partman.trg_purge_fail BEFORE DELETE ON partman.part_log FOR EACH ROW
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'purge blocked';
INSERT INTO partman.part_log (action, status, message, logged_at) VALUES ('maintenance', 'ok', 'old-block', NOW(3) - INTERVAL 400 DAY);
CALL tap.lives_ok('CALL partman.run_maintenance()', 'a failing purge does not fail the run');
DROP TRIGGER partman.trg_purge_fail;
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''alert'' AND message = ''part_log purge failed: errno 1644: purge blocked''', '1', 'a failing purge logs one alert with errno and message');

CALL tap.finish();
