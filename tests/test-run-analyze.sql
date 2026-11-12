-- run_analyze: ANALYZE TABLE on one managed table or on all of them, logged as action analyze
-- (ANALYZE prints its own Table/Op/Msg_type/Msg_text lines, which are not TAP lines).
CALL tap.plan(20);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
CREATE TABLE t.o (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.o', 'id', '1000', '{"premake": 2}');
SET @lwt = @@SESSION.lock_wait_timeout;

CALL tap.query_is('SELECT value FROM partman.part_settings WHERE name = ''analyze''', 'off', 'setting analyze is off: the manual call does not depend on it');
CALL tap.lives_ok('CALL partman.run_analyze(''t.events'')', 'analyze one table');
CALL tap.log_count_is('t.events', 'analyze', 'ok', 1, 'logged once');
CALL tap.log_count_is('t.o', 'analyze', NULL, 0, 'the other table untouched');
CALL tap.query_is('SELECT statement FROM partman.part_log WHERE action = ''analyze'' ORDER BY id DESC LIMIT 1',
                  'ANALYZE TABLE `t`.`events`', 'statement with quoted names');
CALL tap.query_is('SELECT run_id IS NULL FROM partman.part_log WHERE action = ''analyze'' ORDER BY id DESC LIMIT 1', '1',
                  'manual call: no maintenance run id');

CALL tap.lives_ok('CALL partman.run_analyze(NULL)', 'analyze every managed table');
CALL tap.log_count_is(NULL, 'analyze', 'ok', 3, 'one more row per managed table');
CALL tap.query_is('SELECT GROUP_CONCAT(table_name ORDER BY id) FROM (SELECT id, table_name FROM partman.part_log WHERE action = ''analyze'' ORDER BY id DESC LIMIT 2) AS x',
                  'events,o', 'tables in schema/name order');
CALL partman.run_analyze('`t`.`o`');
CALL tap.log_count_is('t.o', 'analyze', 'ok', 2, 'quoted name accepted');
CALL tap.query_is('SELECT @@SESSION.lock_wait_timeout = @lwt', '1', 'lock_wait_timeout restored');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE maintenance_last_run IS NOT NULL', '0', 'part_config untouched');

CALL tap.throws_ok('CALL partman.run_analyze(''t.nope'')', '^partman: not managed: t.nope', 'unmanaged table refused');

-- the statistics really change
INSERT INTO t.events (created_at) SELECT '2026-11-10 08:00:00' FROM information_schema.COLUMNS LIMIT 300;
CALL partman.run_analyze('t.events');
CALL tap.query_is('SELECT TABLE_ROWS BETWEEN 200 AND 400 FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events'' AND PARTITION_NAME = ''p20261110''', '1', 'row estimate follows ANALYZE');

-- lock_wait_timeout 0 in part_config counts as 1: the call succeeds and the session value comes back
UPDATE partman.part_config SET lock_wait_timeout = 0 WHERE table_name = 'events';
CALL tap.lives_ok('CALL partman.run_analyze(''t.events'')', 'analyze with lock_wait_timeout 0 in part_config');
CALL tap.query_is('SELECT @@SESSION.lock_wait_timeout = @lwt', '1', 'lock_wait_timeout restored after the clamped run');
UPDATE partman.part_config SET lock_wait_timeout = 5 WHERE table_name = 'events';

-- a table that is gone: one table raises, all tables carry on
DROP TABLE t.o;
CALL tap.lives_ok('CALL partman.run_analyze(NULL)', 'all tables: a missing one does not stop the run');
CALL tap.log_count_is('t.o', 'analyze', 'error', 1, 'the failure is logged');
CALL tap.log_count_is('t.events', 'analyze', 'ok', 5, 'the table after it was analyzed');
CALL tap.throws_ok('CALL partman.run_analyze(''t.o'')', '^partman: table does not exist: t.o', 'one missing table raises');

CALL tap.finish();
