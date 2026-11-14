-- Huge-table conversion: the copy up to D-1 stopped and resumed. Stopped on purpose ("batches": N, twice) and stopped by
-- a failing batch (a conflicting row in the new table): the position is kept, a failed batch is rolled back whole, and
-- the next call continues from the position. The final table has the exact count and the same checksum as the source,
-- with no duplicate. (A killed connection is in tests/shell/test-conv-resume-kill.sh.)
-- Plan: 27 assertions.
CALL tap.plan(27);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.digits (d INT NOT NULL PRIMARY KEY);
INSERT INTO t.digits VALUES (0), (1), (2), (3), (4), (5), (6), (7), (8), (9);
CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id), KEY ix_v (v));
INSERT INTO t.ev (created_at, v)
  SELECT TIMESTAMP('2026-10-20 00:00:00') + INTERVAL (n DIV 30) DAY + INTERVAL (n MOD 30) HOUR, n
    FROM (SELECT a.d + 10 * b.d + 100 * c.d AS n FROM t.digits a, t.digits b, t.digits c WHERE c.d < 6) x ORDER BY n;
CREATE TABLE t.ev_new LIKE t.ev;
ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.ev_new', 'created_at', '1 day', '{"start_partition": "2026-10-20", "premake": 4}');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '600', 'setup: 600 rows');

-- stopped on purpose after two batches of 100
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.ev_new'', ''t.ev'', ''{"batch_size": 100, "batches": 2}'')', 'first call: two batches');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '200', 'two batches: 200 rows');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''ev_new''', '1', 'the marker says a copy is unfinished');
CALL tap.query_is('SELECT partition_data_position IS NOT NULL FROM partman.part_config WHERE table_name = ''ev_new''', '1', 'the position is kept');
CALL tap.query_is('SELECT MAX(id) FROM t.ev_new', '200', 'the copy is at id 200');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.ev_new'', ''t.ev'', ''{"batch_size": 100, "batches": 1}'')', 'second call: one more batch');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '300', 'resumed: 300 rows, none copied twice');

-- a batch that fails: row 350 of the new table already exists with other values
INSERT INTO t.ev_new (id, created_at, v) SELECT id, created_at, 99999 FROM t.ev WHERE id = 350;
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.ev_new'', ''t.ev'', ''{"batch_size": 100}'')', '^partman: batch failed, rolled back: errno 1062',
                   'the batch with the conflicting row fails');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '301', 'the failed batch (301 to 400) was rolled back whole: the 300 rows and the conflicting one');
CALL tap.query_is('SELECT MAX(id) FROM t.ev_new WHERE v <> 99999', '300', 'no row of the failed batch landed');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''ev_new''', '1', 'the marker stays after the failure');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ev_new'' AND action = ''partition_data'' AND status = ''error''', '1', 'the failure is logged');

-- the conflict removed, the same call resumes
DELETE FROM t.ev_new WHERE v = 99999;
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '300', 'conflicting row removed');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.ev_new'', ''t.ev'', ''{"batch_size": 100}'')', 'resume to the end');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '600', 'the exact count');
CALL tap.query_is('SELECT COUNT(*) - COUNT(DISTINCT id) FROM t.ev_new', '0', 'no id twice');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new WHERE v = 99999', '0', 'the conflicting value is gone');
CALL tap.query_is('SELECT CONCAT(partition_data_in_progress, ''/'', partition_data_position IS NULL) FROM partman.part_config WHERE table_name = ''ev_new''', '0/1',
                  'marker and position cleared');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ev_new'' AND action = ''partition_data'' AND message LIKE ''done: %''', '1', 'done logged once');
CALL tap.query_is('SELECT (SELECT SUM(CRC32(CONCAT_WS(''|'', id, created_at, v))) FROM t.ev_new) = (SELECT SUM(CRC32(CONCAT_WS(''|'', id, created_at, v))) FROM t.ev)', '1',
                  'same checksum as the source');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev o WHERE NOT EXISTS (SELECT 1 FROM t.ev_new p WHERE p.id = o.id AND p.created_at = o.created_at AND p.v = o.v)', '0',
                  'every source row is in the new table, with its values');
CALL tap.partition_rows_is('t', 'ev_new', 'pmax', 0, 'nothing in pmax');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '600', 'the source keeps its rows');

-- an order of the copy changed in the middle is a resume with a different order: documented to need the same one
CREATE TABLE t.ev2 LIKE t.ev;
INSERT INTO t.ev2 SELECT * FROM t.ev;
CREATE TABLE t.ev2_new LIKE t.ev;
ALTER TABLE t.ev2_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.ev2_new', 'created_at', '1 day', '{"start_partition": "2026-10-20", "premake": 4}');
CALL partman.partition_data_proc('t.ev2_new', 't.ev2', '{"batch_size": 100, "batches": 2, "order": "DESC"}');
CALL tap.query_is('SELECT MIN(id) FROM t.ev2_new', '401', 'DESC: the newest 200 rows come first');
CALL partman.partition_data_proc('t.ev2_new', 't.ev2', '{"batch_size": 100, "order": "DESC"}');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev2_new', '600', 'DESC resumed with the same order: exact count');
CALL tap.query_is('SELECT (SELECT SUM(CRC32(CONCAT_WS(''|'', id, created_at, v))) FROM t.ev2_new) = (SELECT SUM(CRC32(CONCAT_WS(''|'', id, created_at, v))) FROM t.ev2)', '1',
                  'DESC: same checksum');

CALL tap.finish();
