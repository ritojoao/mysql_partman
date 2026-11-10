-- run_maintenance_proc(p_wait, p_analyze): same work as run_maintenance, with a pause between tables
CALL tap.plan(22);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.w1 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.w2 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.w3 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CREATE TABLE t.e1 (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.w1', 'c', '1 day', '{"premake": 1}');
CALL partman.create_partition('t.w2', 'c', '1 day', '{"premake": 1}');
CALL partman.create_partition('t.w3', 'c', '1 day', '{"premake": 1}');
CALL partman.create_partition('t.e1', 'c', '1 day', '{"premake": 1, "automatic_maintenance": "off"}');
CALL tap.query_is('SELECT value FROM partman.part_settings WHERE name = ''maintenance_wait''', '0', 'default maintenance_wait is 0');

-- p_wait = 1 with three tables: two pauses
CALL tap.set_now('2026-11-11 12:00:00');
SET @t0 = SYSDATE(6);
CALL partman.run_maintenance_proc(1, NULL);
SET @el = TIMESTAMPDIFF(MICROSECOND, @t0, SYSDATE(6));
CALL tap.query_is('SELECT @el >= 2000000', '1', 'p_wait = 1, three tables: at least 2 s');
CALL tap.query_is('SELECT @el < 6000000', '1', 'and not one pause per table plus one');
CALL tap.partitions_are('t', 'w1', 'p20261110,p20261111,p20261112,pmax', 'w1 maintained');
CALL tap.partitions_are('t', 'w3', 'p20261110,p20261111,p20261112,pmax', 'w3 maintained');
CALL tap.partitions_are('t', 'e1', 'p20261110,p20261111,pmax', 'automatic_maintenance off: skipped');
CALL tap.query_is('SELECT COUNT(DISTINCT run_id) FROM partman.part_log WHERE action = ''premake'' AND status = ''ok''', '1', 'one run_id for the call');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''premake'' AND status = ''ok''', '3', 'three tables logged');

-- NULL follows the setting
UPDATE partman.part_settings SET value = '1' WHERE name = 'maintenance_wait';
CALL tap.set_now('2026-11-12 12:00:00');
SET @t0 = SYSDATE(6);
CALL partman.run_maintenance_proc(NULL, NULL);
SET @el = TIMESTAMPDIFF(MICROSECOND, @t0, SYSDATE(6));
CALL tap.query_is('SELECT @el >= 2000000', '1', 'p_wait NULL uses maintenance_wait = 1');
CALL tap.partition_count_is('t', 'w2', 5, 'work done with the pauses');

-- 0 overrides the setting. The setting is raised to 4 s so that a pause cannot hide in the noise of a loaded
-- server: three tables with pauses would take 8 s or more, and the work itself takes far less than 6 s.
UPDATE partman.part_settings SET value = '4' WHERE name = 'maintenance_wait';
CALL tap.set_now('2026-11-13 12:00:00');
SET @t0 = SYSDATE(6);
CALL partman.run_maintenance_proc(0, NULL);
SET @el = TIMESTAMPDIFF(MICROSECOND, @t0, SYSDATE(6));
CALL tap.query_is('SELECT @el < 6000000', '1', 'p_wait = 0 skips the pauses the setting asks for');

-- negative is 0
CALL tap.set_now('2026-11-14 12:00:00');
SET @t0 = SYSDATE(6);
CALL tap.lives_ok('CALL partman.run_maintenance_proc(-3, NULL)', 'negative wait accepted');
SET @el = TIMESTAMPDIFF(MICROSECOND, @t0, SYSDATE(6));
CALL tap.query_is('SELECT @el < 6000000', '1', 'and treated as 0');

-- a single table never pauses
UPDATE partman.part_config SET automatic_maintenance = 0 WHERE table_name IN ('w2', 'w3');
CALL tap.set_now('2026-11-15 12:00:00');
SET @t0 = SYSDATE(6);
CALL partman.run_maintenance_proc(20, NULL);
SET @el = TIMESTAMPDIFF(MICROSECOND, @t0, SYSDATE(6));
CALL tap.query_is('SELECT @el < 10000000', '1', 'one table, p_wait = 20: no pause');
UPDATE partman.part_settings SET value = '1' WHERE name = 'maintenance_wait';
UPDATE partman.part_config SET automatic_maintenance = 1 WHERE table_name IN ('w2', 'w3');

-- run_maintenance() also uses maintenance_wait; e1 joins once enabled
UPDATE partman.part_config SET automatic_maintenance = 1 WHERE table_name = 'e1';
CALL tap.set_now('2026-11-16 12:00:00');
SET @t0 = SYSDATE(6);
CALL partman.run_maintenance();
SET @el = TIMESTAMPDIFF(MICROSECOND, @t0, SYSDATE(6));
CALL tap.query_is('SELECT @el >= 3000000', '1', 'run_maintenance(): four tables, three pauses');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''e1'' AND PARTITION_NAME = ''p20261117''', '1', 'e1 maintained once enabled');
CALL tap.query_is('SELECT GROUP_CONCAT(n ORDER BY n) FROM (SELECT COUNT(*) AS n FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME IN (''w1'', ''w2'', ''w3'') GROUP BY TABLE_NAME) x',
                  '9,9,9', 'run_maintenance() and the proc leave the same layout');

-- p_analyze is accepted
UPDATE partman.part_settings SET value = '0' WHERE name = 'maintenance_wait';
CALL tap.lives_ok('CALL partman.run_maintenance_proc(0, 1)', 'p_analyze = 1');
CALL tap.lives_ok('CALL partman.run_maintenance_proc(NULL, 0)', 'p_analyze = 0');

-- an error in one table does not stop the proc
UPDATE partman.part_config SET partition_interval = 'garbage' WHERE table_name = 'w2';
CALL tap.set_now('2026-11-17 12:00:00');
CALL partman.run_maintenance_proc(0, NULL);
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME IN (''w1'', ''w3'') AND PARTITION_NAME = ''p20261118''', '2', 'the others keep going');
CALL tap.query_is('SELECT maintenance_last_run IS NULL FROM partman.part_config WHERE table_name = ''w2''', '1', 'failure recorded');
CALL tap.query_is('SELECT IS_FREE_LOCK(''partman.maintenance'')', '1', 'lock released');

CALL tap.finish();
