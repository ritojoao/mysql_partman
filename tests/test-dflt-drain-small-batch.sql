-- Regression: rows that wait in pmax are drained with a batch_size far below the rows per partition, by both
-- methods (reorganize, stage). Nothing is lost or duplicated (count, distinct ids, sums, row by row against a
-- snapshot), pmax ends empty, and running the drain again is a no-op without a key error.
CALL tap.plan(31);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- 240 rows over 6 days (2026-12-01..06), 40 per day, all of them in pmax
CREATE TABLE t.nums (n INT NOT NULL PRIMARY KEY);
INSERT INTO t.nums SELECT a.N + b.N * 10 + c.N * 100 + 1
  FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a,
       (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) b,
       (SELECT 0 N UNION SELECT 1 UNION SELECT 2) c
  WHERE a.N + b.N * 10 + c.N * 100 + 1 <= 240;

CREATE TABLE t.p (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.s (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.p', 'created_at', '1 day', '{"premake": 1}');
CALL partman.create_partition('t.s', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.p SELECT n, TIMESTAMP('2026-12-01 00:00:00') + INTERVAL (n % 6) DAY + INTERVAL n MINUTE, n * 3 FROM t.nums;
INSERT INTO t.s SELECT * FROM t.p;
CREATE TABLE t.snap AS SELECT * FROM t.p;
CALL tap.query_is('SELECT COUNT(*) FROM t.snap', '240', 'snapshot taken');
CALL tap.partition_rows_is('t', 'p', 'pmax', 240, 'reorganize table: all rows start in pmax');
CALL tap.partition_rows_is('t', 's', 'pmax', 240, 'stage table: all rows start in pmax');

-- method reorganize, batch_size 7 (40 rows per day)
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.p'', NULL, ''{"batch_size": 7}'')', 'reorganize drain, batch_size 7');
CALL tap.partition_rows_is('t', 'p', 'pmax', 0, 'reorganize: pmax empty');
CALL tap.query_is('SELECT CONCAT(COUNT(*), ''/'', COUNT(DISTINCT id), ''/'', SUM(id), ''/'', SUM(v)) FROM t.p', '240/240/28920/86760', 'reorganize: count, distinct ids and sums unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM t.snap s LEFT JOIN t.p x ON x.id = s.id AND x.created_at = s.created_at AND x.v <=> s.v WHERE x.id IS NULL', '0', 'reorganize: every snapshot row is still there, unchanged');
CALL tap.partition_rows_is('t', 'p', 'p20261201', 40, 'reorganize: day 1 holds its 40 rows');
CALL tap.partition_rows_is('t', 'p', 'p20261206', 40, 'reorganize: day 6 holds its 40 rows');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''p'' AND action = ''partition_data'' AND message LIKE ''slice %''', '6', 'reorganize: a slice covers whole partitions, 6 slices');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''p'' AND status = ''error''', '0', 'reorganize: no error logged');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''p''', '0', 'reorganize: marker cleared');

-- method stage, batch_size 7: several batches inside one partition
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.s'', NULL, ''{"method": "stage", "batch_size": 7}'')', 'stage drain, batch_size 7');
CALL tap.partition_rows_is('t', 's', 'pmax', 0, 'stage: pmax empty');
CALL tap.query_is('SELECT CONCAT(COUNT(*), ''/'', COUNT(DISTINCT id), ''/'', SUM(id), ''/'', SUM(v)) FROM t.s', '240/240/28920/86760', 'stage: count, distinct ids and sums unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM t.snap s LEFT JOIN t.s x ON x.id = s.id AND x.created_at = s.created_at AND x.v <=> s.v WHERE x.id IS NULL', '0', 'stage: every snapshot row is still there, unchanged');
CALL tap.partition_rows_is('t', 's', 'p20261203', 40, 'stage: day 3 holds its 40 rows');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''s_pmax_stage''', '0', 'stage: staging table dropped');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''s'' AND status = ''error''', '0', 'stage: no error logged');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''s''', '0', 'stage: marker cleared');

-- run again on the drained tables: no-op, no duplicate key, same content
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.p'', NULL, ''{"batch_size": 7}'')', 'reorganize: second run on a drained table');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.s'', NULL, ''{"method": "stage", "batch_size": 7}'')', 'stage: second run on a drained table');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.p'', NULL, NULL)', 'reorganize: third run, default options');
CALL tap.query_is('SELECT CONCAT(COUNT(*), ''/'', COUNT(DISTINCT id), ''/'', SUM(id), ''/'', SUM(v)) FROM t.p', '240/240/28920/86760', 'reorganize: unchanged after the repeats');
CALL tap.query_is('SELECT CONCAT(COUNT(*), ''/'', COUNT(DISTINCT id), ''/'', SUM(id), ''/'', SUM(v)) FROM t.s', '240/240/28920/86760', 'stage: unchanged after the repeat');
CALL tap.partition_rows_is('t', 'p', 'pmax', 0, 'reorganize: pmax still empty');
CALL tap.partition_rows_is('t', 's', 'pmax', 0, 'stage: pmax still empty');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name IN (''p'', ''s'') AND status = ''error''', '0', 'repeats logged no error');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''p'' AND message = ''done: pmax is empty''', '3', 'reorganize: each run ended with "done"');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''p'' AND action = ''create_partition'' AND statement LIKE ''%REORGANIZE PARTITION pmax%''', '6', 'repeats ran no further REORGANIZE of pmax');
CALL tap.query_is('SELECT SUM(partition_data_in_progress) FROM partman.part_config WHERE table_name IN (''p'', ''s'')', '0', 'no marker left');

CALL tap.finish();
