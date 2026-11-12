-- ANALYZE PARTITION of the partition that stopped being current, after new partitions were created
CALL tap.plan(18);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
INSERT INTO t.events (created_at) VALUES ('2026-11-10 08:00:00'), ('2026-11-11 08:00:00'), ('2026-11-12 08:00:00');
CALL tap.query_is('SELECT value FROM partman.part_settings WHERE name = ''analyze''', 'off', 'setting analyze is off by default');

-- off: partitions are created, nothing is analyzed
CALL tap.set_now('2026-11-11 03:00:00');
CALL partman.run_maintenance();
CALL tap.has_partition('t', 'events', 'p20261114', 'premake ran');
CALL tap.log_count_is('t.events', 'analyze', NULL, 0, 'analyze off: nothing analyzed');

-- setting on: the partition before the current one (current = 11-12, previous = p20261111)
UPDATE partman.part_settings SET value = 'on' WHERE name = 'analyze';
CALL tap.set_now('2026-11-12 03:00:00');
CALL partman.run_maintenance();
CALL tap.log_count_is('t.events', 'analyze', 'ok', 1, 'setting on: one analyze');
CALL tap.query_is('SELECT statement FROM partman.part_log WHERE action = ''analyze'' ORDER BY id DESC LIMIT 1',
                  'ALTER TABLE `t`.`events` ANALYZE PARTITION `p20261111`', 'it is the partition that stopped receiving rows');

-- a run that creates nothing analyzes nothing
CALL partman.run_maintenance();
CALL tap.log_count_is('t.events', 'analyze', NULL, 1, 'no new partitions: no new analyze');

-- analyze_new_partition = 0 beats the setting, 1 beats it the other way
UPDATE partman.part_config SET analyze_new_partition = 0 WHERE table_name = 'events';
CALL tap.set_now('2026-11-13 03:00:00');
CALL partman.run_maintenance();
CALL tap.log_count_is('t.events', 'analyze', NULL, 1, 'analyze_new_partition = 0 with the setting on: nothing');
UPDATE partman.part_settings SET value = 'off' WHERE name = 'analyze';
UPDATE partman.part_config SET analyze_new_partition = 1 WHERE table_name = 'events';
CALL tap.set_now('2026-11-14 03:00:00');
CALL partman.run_maintenance();
CALL tap.log_count_is('t.events', 'analyze', 'ok', 2, 'analyze_new_partition = 1 with the setting off: analyzed');
CALL tap.query_is('SELECT statement LIKE ''%`p20261113`'' FROM partman.part_log WHERE action = ''analyze'' ORDER BY id DESC LIMIT 1',
                  '1', 'previous partition again');

-- the argument beats both
CALL tap.set_now('2026-11-15 03:00:00');
CALL partman.run_maintenance_table('t.events', 0, FALSE);
CALL tap.log_count_is('t.events', 'analyze', NULL, 2, 'p_analyze = 0: nothing');
UPDATE partman.part_config SET analyze_new_partition = NULL WHERE table_name = 'events';
CALL tap.set_now('2026-11-16 03:00:00');
CALL partman.run_maintenance_proc(0, 1);
CALL tap.log_count_is('t.events', 'analyze', 'ok', 3, 'run_maintenance_proc(0, 1): analyzed');

-- p_analyze other than 0, 1 or NULL is refused
CALL tap.throws_ok('CALL partman.run_maintenance_table(''t.events'', 2, FALSE)', '^partman: analyze must be 0, 1 or NULL', 'p_analyze = 2 refused');
CALL tap.throws_ok('CALL partman.run_maintenance_proc(0, -1)', '^partman: analyze must be 0, 1 or NULL', 'run_maintenance_proc p_analyze = -1 refused');

-- a dry run plans it and runs nothing
CALL tap.set_now('2026-11-17 03:00:00');
CALL partman.run_maintenance_table('t.events', 1, TRUE);
CALL tap.log_count_is('t.events', 'analyze', 'dry_run', 1, 'dry run logs the ANALYZE');
CALL tap.log_count_is('t.events', 'analyze', 'ok', 3, 'and does not run it');

-- id partitions: the partition before the one that holds MAX(id)
CREATE TABLE t.ids (id BIGINT NOT NULL PRIMARY KEY);
CALL partman.create_parent('t.ids', 'id', 'id', '10', 3);
INSERT INTO t.ids VALUES (1), (15);
CALL partman.run_maintenance_table('t.ids', 1, FALSE);
CALL tap.query_is('SELECT statement FROM partman.part_log WHERE action = ''analyze'' AND table_name = ''ids'' ORDER BY id DESC LIMIT 1',
                  'ALTER TABLE `t`.`ids` ANALYZE PARTITION `p0`', 'id table: previous partition of the one holding MAX(id)');
CALL tap.log_count_is(NULL, 'analyze', 'error', 0, 'no analyze error');
CALL tap.query_is('SELECT maintenance_last_run IS NOT NULL FROM partman.part_config WHERE table_name = ''ids''', '1',
                  'the run succeeded');

CALL tap.finish();
