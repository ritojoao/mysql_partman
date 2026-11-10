-- one broken table does not stop the others; automatic_maintenance = 0 is skipped by run_maintenance only
CALL tap.plan(15);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.bad (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.bad2 (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.good (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.manual (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.bad', 'created_at', 'time', '1 day', 2);
CALL partman.create_parent('t.bad2', 'created_at', 'time', '1 day', 2);
CALL partman.create_parent('t.good', 'created_at', 'time', '1 day', 2);
CALL partman.create_parent('t.manual', 'created_at', 'time', '1 day', 2);

DROP TABLE t.bad;                                                                   -- behind partman's back
UPDATE partman.part_config SET partition_interval = 'garbage' WHERE table_name = 'bad2';  -- raises inside maintenance
UPDATE partman.part_config SET automatic_maintenance = 0 WHERE table_name = 'manual';

CALL tap.set_now('2026-11-12 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run_maintenance does not fail');
CALL tap.partitions_are('t', 'good', 'p20261110,p20261111,p20261112,p20261113,p20261114,pmax', 'healthy table maintained after two broken ones');
CALL tap.log_count_is('t.bad', 'maintenance', 'error', 1, 'dropped table: error logged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''bad'' AND message LIKE ''%unexpected layout%''',
                  '1', 'dropped table: message says unexpected layout');
CALL tap.log_count_is('t.bad2', 'maintenance', 'error', 1, 'invalid interval: error logged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''bad2'' AND message LIKE ''%invalid time interval: garbage%''',
                  '1', 'invalid interval: message from the exception');
CALL tap.log_count_is('t.good', NULL, 'error', 0, 'healthy table: no error');
CALL tap.partitions_are('t', 'manual', 'p20261110,p20261111,p20261112,pmax', 'automatic_maintenance = 0 skipped by run_maintenance');
CALL tap.query_is('SELECT IS_FREE_LOCK(''partman.maintenance'')', '1', 'lock released after errors');

CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.manual'', NULL, FALSE)', 'run_maintenance_table on the manual table');
CALL tap.partitions_are('t', 'manual', 'p20261110,p20261111,p20261112,p20261113,p20261114,pmax', 'handled when asked by name');
CALL tap.query_is('SELECT maintenance_last_run IS NOT NULL FROM partman.part_config WHERE table_name = ''manual''', '1', 'maintenance_last_run set');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.bad2'', NULL, FALSE)', 'broken table by name: logged, not raised');
CALL tap.log_count_is('t.bad2', 'maintenance', 'error', 2, 'second error logged');
CALL tap.throws_ok('CALL partman.run_maintenance_table(''t.nosuch'', NULL, FALSE)', 'not managed', 'unknown table is rejected');

CALL tap.finish();
