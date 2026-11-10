-- partition_data_proc without a source table: drain pmax in bounded REORGANIZE slices, for time and id
-- partitions, other layouts, a stop by batches and the resume, and the refusals
CALL tap.plan(34);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- 30 rows, one per day from 2026-11-20: all of them wait in pmax
CREATE TABLE t.p (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.p', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.p SELECT n, TIMESTAMP('2026-11-19 06:00:00') + INTERVAL n DAY, n
  FROM (SELECT a.N + b.N * 10 + 1 AS n FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a,
                                          (SELECT 0 N UNION SELECT 1 UNION SELECT 2) b) x;
CALL tap.partition_rows_is('t', 'p', 'pmax', 30, 'all rows start in pmax');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.p'', NULL, ''{"batch_size": 10}'')', 'drain in slices of 10');
CALL tap.partition_rows_is('t', 'p', 'pmax', 0, 'pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.p', '30', 'no row lost');
CALL tap.has_partition('t', 'p', 'p20261219', 'partition of the last row');
CALL tap.partition_rows_is('t', 'p', 'p20261120', 1, 'first row in its day');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''p'' AND action = ''partition_data'' AND message LIKE ''slice %''', '3', 'three slices');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''p'' AND action = ''partition_data'' AND message = ''done: pmax is empty''', '1', 'done logged');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''p''', '0', 'marker cleared');
-- each slice was its own statement
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''p'' AND action = ''create_partition'' AND statement LIKE ''%REORGANIZE PARTITION pmax%''', '3', 'one REORGANIZE per slice');

-- a second run on a drained table is a no-op
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.p'', NULL, NULL)', 'again on an empty pmax');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''p'' AND message = ''done: pmax is empty''', '2', 'done again');

-- many rows with the same control value: one slice takes them all
CREATE TABLE t.s (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.s', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.s SELECT n, '2026-12-01 10:00:00' FROM (SELECT a.N + b.N * 10 + 1 AS n FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a, (SELECT 0 N UNION SELECT 1) b) x WHERE n <= 12;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.s'', NULL, ''{"batch_size": 5}'')', 'rows sharing one day, slice of 5');
CALL tap.partition_rows_is('t', 's', 'p20261201', 12, 'all 12 rows in their day');
CALL tap.partition_rows_is('t', 's', 'pmax', 0, 'pmax empty');

-- stop by batches and resume
CREATE TABLE t.r (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.r', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.r SELECT id, created_at FROM t.p WHERE id <= 12;
CALL partman.partition_data_proc('t.r', NULL, '{"batch_size": 4, "batches": 1}');
CALL tap.query_is('SELECT CONCAT(partition_data_in_progress, '' '', JSON_EXTRACT(partition_data_position, ''$.mode''), '' '', JSON_EXTRACT(partition_data_position, ''$.slices'')) FROM partman.part_config WHERE table_name = ''r''',
                  '1 "pmax" 1', 'stopped after 1 slice, position stored');
CALL tap.query_is('SELECT (SELECT COUNT(*) FROM t.r PARTITION (pmax)) BETWEEN 1 AND 8', '1', 'pmax has rows left');
CREATE TABLE t.q (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.r'', ''t.q'', NULL)', '^partman: an unfinished pmax run exists; finish it first', 'a source run is refused meanwhile');
CALL partman.partition_data_proc('t.r', NULL, '{"batch_size": 4}');
CALL tap.partition_rows_is('t', 'r', 'pmax', 0, 'resume drains the rest');
CALL tap.query_is('SELECT COUNT(*) FROM t.r', '12', 'no row lost');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''r''', '0', 'marker cleared');

-- id partitions
CREATE TABLE t.i (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.i', 'id', '100', '{"premake": 1}');
INSERT INTO t.i SELECT n * 10, n FROM (SELECT a.N + b.N * 10 + 1 AS n FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a, (SELECT 0 N UNION SELECT 1 UNION SELECT 2) b) x;
CALL tap.query_is('SELECT (SELECT COUNT(*) FROM t.i PARTITION (pmax)) > 0', '1', 'id: rows wait in pmax');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.i'', NULL, ''{"batch_size": 7}'')', 'id partitions');
CALL tap.partition_rows_is('t', 'i', 'pmax', 0, 'id: pmax empty');
CALL tap.has_partition('t', 'i', 'p300', 'id: partition of the highest id');
CALL tap.query_is('SELECT COUNT(*) FROM t.i', '30', 'id: no row lost');

-- uuid7
SET SESSION time_zone = '+00:00';
CREATE TABLE t.u (id BINARY(16) NOT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.u', 'id', '1 day', '{"premake": 1, "uuid": "v7"}');
INSERT INTO t.u VALUES (UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-20 12:00:00') * 1000), 12, '0'), '70008000000000000001'))),
                       (UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-24 12:00:00') * 1000), 12, '0'), '70008000000000000002'))),
                       (UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-28 12:00:00') * 1000), 12, '0'), '70008000000000000003')));
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.u'', NULL, ''{"batch_size": 2}'')', 'uuid7 drain');
CALL tap.partition_rows_is('t', 'u', 'pmax', 0, 'uuid7: pmax empty');
CALL tap.has_partition('t', 'u', 'p20261128', 'uuid7: partition of the last row');

-- refusals
CREATE TABLE t.np (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.np', 'created_at', '1 day', '{"premake": 1, "pmax": false}');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.np'', NULL, NULL)', '^partman: the table has no pmax partition', 'no pmax: nothing to drain');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.p'', NULL, ''{"delete_source": true}'')', '^partman: option delete_source needs a source table', 'delete_source without a source');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.p'', NULL, ''{"batch_size": "many"}'')', '^partman: option batch_size must be an integer', 'batch_size text');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name IN (''np'', ''p'') LIMIT 1', '0', 'refusals leave no marker');
-- LIST COLUMNS has no pmax: refused the same way
CREATE TABLE t.l (id BIGINT NOT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.l', 'id', '1', '{"premake": 1, "list": true}');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.l'', NULL, NULL)', '^partman: the table has no pmax partition', 'LIST COLUMNS: nothing to drain');

CALL tap.finish();
