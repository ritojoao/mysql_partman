-- raise_on_error: opt-in; a run with a failed table raises after every table has run.
CALL tap.plan(9);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.a (id BIGINT NOT NULL PRIMARY KEY);
CALL partman.create_partition('t.a', 'id', '10', '{"premake": 2}');
CREATE TABLE t.b (id BIGINT NOT NULL PRIMARY KEY);
CALL partman.create_partition('t.b', 'id', '10', '{"premake": 2}');
ALTER TABLE t.a REMOVE PARTITIONING;

CALL tap.lives_ok('CALL partman.run_maintenance()', 'default: a failed table is only logged');

INSERT INTO partman.part_settings (name, value) VALUES ('raise_on_error', 'on');
INSERT INTO t.b VALUES (15);
CALL tap.throws_ok('CALL partman.run_maintenance()', '^partman: maintenance run [0-9]+: 1 table[(]s[)] failed$',
                   'on: run_maintenance raises');
CALL tap.has_partition('t', 'b', 'p30', 'the other table was still maintained');
CALL tap.query_is('SELECT IS_FREE_LOCK(''partman.maintenance'')', '1', 'the lock is released');
CALL tap.throws_ok('CALL partman.run_maintenance_table(''t.a'', NULL, FALSE)', '1 table[(]s[)] failed',
                   'run_maintenance_table raises too');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.a'', NULL, TRUE)', 'a dry run does not raise');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.b'', NULL, FALSE)', 'a clean run does not raise');
UPDATE partman.part_settings SET value = 'off' WHERE name = 'raise_on_error';
CALL tap.lives_ok('CALL partman.run_maintenance()', 'off: no error raised');
CALL tap.query_is('SELECT COUNT(*) > 0 FROM partman.part_log WHERE table_name = ''a'' AND status = ''error''', '1',
                  'the failure is in part_log');
DELETE FROM partman.part_settings WHERE name = 'raise_on_error';
CALL tap.finish();
