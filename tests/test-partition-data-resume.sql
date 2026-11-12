-- partition_data_proc: stop by batches, the stored position, resume, the marker that keeps maintenance and
-- undo_partition away, a failed batch rolled back whole, and the refusals of a run that is not finished
CALL tap.plan(39);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.src (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.src SELECT n, TIMESTAMP('2026-11-01 06:00:00') + INTERVAL n DAY, n
  FROM (SELECT a.N + b.N * 10 + 1 AS n FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a,
                                          (SELECT 0 N UNION SELECT 1) b) x;
CREATE TABLE t.dst (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.dst', 'created_at', '1 day', '{"premake": 1}');

-- stop after 2 batches of 4
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst'', ''t.src'', ''{"batch_size": 4, "batches": 2}'')', 'two batches');
CALL tap.query_is('SELECT COUNT(*) FROM t.dst', '8', '8 rows after 2 batches of 4');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''dst''', '1', 'marker set');
CALL tap.query_is('SELECT JSON_EXTRACT(partition_data_position, ''$.key'') FROM partman.part_config WHERE table_name = ''dst''', '["8"]', 'position: last key of the last batch');
CALL tap.query_is('SELECT JSON_EXTRACT(partition_data_position, ''$.rows'') FROM partman.part_config WHERE table_name = ''dst''', '8', 'position: rows so far');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dst'' AND message LIKE ''stopped after 2 batches%''', '1', 'stop logged');
CALL tap.partition_rows_is('t', 'dst', 'pmax', 0, 'nothing in pmax so far');

-- maintenance skips the table, undo_partition refuses it
CALL tap.set_now('2026-11-15 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance while the marker is set');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dst'' AND action = ''maintenance'' AND status = ''skipped''
                     AND message LIKE ''%partition_data_proc has not finished%''', '1', 'maintenance logged the skip');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dst'' AND action = ''premake''', '0', 'no partition made by maintenance');
CALL tap.query_is('SELECT maintenance_last_run IS NULL FROM partman.part_config WHERE table_name = ''dst''', '1', 'maintenance_last_run untouched');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.dst'', NULL, FALSE)', 'run_maintenance_table while the marker is set');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dst'' AND action = ''maintenance'' AND status = ''skipped''', '2', 'second skip logged');
CALL tap.throws_ok('CALL partman.undo_partition(''t.dst'', 0)', '^partman: partition_data_proc or undo_partition_proc has not finished', 'undo_partition refused');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.dst'', ''t.src'', NULL)', '^partman: partition_data_proc has not finished', 'undo_partition_proc refused');
CALL tap.set_now('2026-11-10 12:00:00');

-- an unfinished source run is not mixed with another source or with a pmax drain
CREATE TABLE t.other (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst'', ''t.other'', NULL)', '^partman: an unfinished run copies from t.src', 'other source refused');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst'', NULL, NULL)', '^partman: an unfinished source run exists; finish it first', 'pmax drain refused');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''dst''', '1', 'marker kept by the refusals');

-- resume: continues after id 8
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst'', ''t.src'', ''{"batch_size": 4}'')', 'resume to the end');
CALL tap.query_is('SELECT COUNT(*) FROM t.dst', '20', 'all 20 rows, none twice');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dst'' AND message LIKE ''resumed after 8 rows''', '1', 'resume logged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dst'' AND message = ''done: 20 rows''', '1', 'total counts the rows before the resume');
CALL tap.query_is('SELECT CONCAT(partition_data_in_progress, ''/'', partition_data_position IS NULL) FROM partman.part_config WHERE table_name = ''dst''', '0/1', 'marker and position cleared');
CALL tap.partition_rows_is('t', 'dst', 'pmax', 0, 'pmax empty');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance runs again');
CALL tap.query_is('SELECT maintenance_last_run IS NOT NULL FROM partman.part_config WHERE table_name = ''dst''', '1', 'and records its run');

-- a batch that fails is rolled back whole, the position stays at the last good batch
CREATE TABLE t.src2 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.src2 SELECT id, created_at, v FROM t.src;
CREATE TABLE t.dst2 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.dst2', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.dst2 SELECT id, created_at, v FROM t.src2 WHERE id = 6;
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst2'', ''t.src2'', ''{"batch_size": 4}'')', '^partman: batch failed, rolled back: errno 1062: Duplicate entry', 'duplicate in batch 2');
CALL tap.query_is('SELECT COUNT(*) FROM t.dst2', '5', 'batch 1 kept (4 rows) plus the existing row, batch 2 rolled back');
CALL tap.query_is('SELECT JSON_EXTRACT(partition_data_position, ''$.key'') FROM partman.part_config WHERE table_name = ''dst2''', '["4"]', 'position at the last good batch');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''dst2''', '1', 'marker stays after an error');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dst2'' AND action = ''partition_data'' AND status = ''error''', '1', 'error logged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dst2'' AND action = ''partition_data'' AND status = ''error'' AND message LIKE ''errno 1062:%''', '1', 'error row carries the errno');
CALL tap.query_is('SELECT @@SESSION.lock_wait_timeout = @@GLOBAL.lock_wait_timeout', '1', 'session lock_wait_timeout restored');
DELETE FROM t.dst2 WHERE id = 6;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.dst2'', ''t.src2'', ''{"batch_size": 4}'')', 'fixed: resume');
CALL tap.query_is('SELECT COUNT(*) FROM t.dst2', '20', 'complete after the resume');

-- a stored position that does not fit the key is refused with a clear message
UPDATE partman.part_config SET partition_data_in_progress = 1, partition_data_position = JSON_OBJECT('mode', 'source', 'source', 't.src2', 'key', JSON_ARRAY(1, 2), 'rows', 3)
 WHERE table_name = 'dst2';
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.dst2'', ''t.src2'', NULL)', '^partman: the stored position does not fit the primary key', 'wrong position');
UPDATE partman.part_config SET partition_data_in_progress = 0, partition_data_position = NULL WHERE table_name = 'dst2';

-- the lock of a running copy: the same table cannot run twice (checked from the shell test test-concurrent-data.sh)
-- sleep between batches is accepted; sleep 0 default
CREATE TABLE t.src3 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.src3 VALUES (1, '2026-11-10 01:00:00', 1), (2, '2026-11-10 02:00:00', 2);
CREATE TABLE t.dst3 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.dst3', 'created_at', '1 day', '{"premake": 1}');
SET @t0 = SYSDATE(3);
CALL partman.partition_data_proc('t.dst3', 't.src3', '{"batch_size": 1, "sleep": 1, "lock_wait_timeout": 5}');
CALL tap.query_is('SELECT TIMESTAMPDIFF(MICROSECOND, @t0, SYSDATE(3)) >= 2000000', '1', 'sleep: 1 second after each of the 2 batches');
CALL tap.query_is('SELECT @@SESSION.lock_wait_timeout = @@GLOBAL.lock_wait_timeout', '1', 'lock_wait_timeout option restored');

-- the unmanaged marker columns default to 0 for new tables
CALL tap.query_is('SELECT CONCAT(undo_in_progress, partition_data_in_progress, partition_data_position IS NULL) FROM partman.part_config WHERE table_name = ''dst3''', '001', 'flags default off');

CALL tap.finish();
