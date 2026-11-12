-- check_default: managed tables that hold rows in pmax, exact or as an existence probe.
CALL tap.plan(16);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
CREATE TABLE t.o (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.o', 'id', '1000', '{"premake": 2}');

CALL tap.lives_ok('CALL partman.check_default(0)', 'check_default runs');
CALL tap.is_empty('SELECT * FROM partman.partman_result', 'nothing in pmax: no rows');
CALL partman.check_default(1);
CALL tap.is_empty('SELECT * FROM partman.partman_result', 'exact count with nothing in pmax: no rows');

INSERT INTO t.events (created_at) VALUES ('2026-12-01 10:00:00'), ('2026-12-02 10:00:00'), ('2026-12-03 10:00:00');
CALL partman.check_default(1);
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '1', 'only the table with rows is listed');
CALL tap.query_is('SELECT CONCAT(table_schema, ''.'', table_name, '' '', row_count) FROM partman.partman_result',
                  't.events 3', 'exact count');
CALL partman.check_default(0);
CALL tap.query_is('SELECT CONCAT(table_name, '' '', row_count) FROM partman.partman_result', 'events 1',
                  'without the exact count: 1 means "at least one row"');
CALL partman.check_default(NULL);
CALL tap.query_is('SELECT CONCAT(table_name, '' '', row_count) FROM partman.partman_result', 'events 1',
                  'NULL is the cheap probe');

INSERT INTO t.o (id) VALUES (50000), (50001);
CALL partman.check_default(1);
CALL tap.query_is('SELECT GROUP_CONCAT(CONCAT(table_name, ''='', row_count) SEPARATOR '','') FROM partman.partman_result',
                  'events=3,o=2', 'id tables are listed too');
CALL tap.query_is('SELECT table_name FROM partman.partman_result LIMIT 1', 'events', 'ordered by schema and table');

-- a table that is not managed is not looked at
CREATE TABLE t.plain (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d))
  PARTITION BY RANGE COLUMNS(d) (PARTITION p0 VALUES LESS THAN ('2026-01-01'), PARTITION pmax VALUES LESS THAN (MAXVALUE));
INSERT INTO t.plain VALUES (1, '2030-01-01');
CALL partman.check_default(1);
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE table_name = ''plain''', '0', 'unmanaged table ignored');

-- a managed table that lost its table, and one without pmax: skipped, no error
DROP TABLE t.o;
CALL tap.lives_ok('CALL partman.check_default(1)', 'a table that no longer exists is skipped');
CALL tap.query_is('SELECT GROUP_CONCAT(table_name) FROM partman.partman_result', 'events', 'only what exists is listed');

CALL partman.run_maintenance_table('t.events', NULL, FALSE);
CALL tap.query_is('SELECT COUNT(*) FROM t.events PARTITION (pmax)', '0', 'maintenance drained pmax (setup for the next check)');
CALL partman.check_default(1);
CALL tap.is_empty('SELECT * FROM partman.partman_result', 'empty again once pmax is drained');

-- has_pmax = 1 in part_config but pmax removed behind its back (error 1735): skipped silently
ALTER TABLE t.events DROP PARTITION pmax;
CALL tap.lives_ok('CALL partman.check_default(1)', 'a table whose pmax was removed is skipped, no error');
CALL tap.is_empty('SELECT * FROM partman.partman_result', 'missing pmax: nothing reported');

CALL tap.finish();
