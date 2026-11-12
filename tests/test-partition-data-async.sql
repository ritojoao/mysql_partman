-- partition_data_async: the queue, the worker driven by partition_data_async_run, a run that stops early, cancel,
-- a job that fails, a job left running by a dead worker, and the disabled event
CALL tap.plan(60);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- 30 rows, one per day from 2026-11-20: all of them wait in pmax
CREATE TABLE t.a (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.a', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.a SELECT n, TIMESTAMP('2026-11-19 06:00:00') + INTERVAL n DAY
  FROM (SELECT d1.N + d2.N * 10 + 1 AS n FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) d1,
                                          (SELECT 0 N UNION SELECT 1 UNION SELECT 2) d2) x;

-- enqueue
CALL partman.partition_data_async('t.a', '{"batch_size": 10}');
CALL tap.query_is('SELECT status FROM partman.partman_result', 'pending', 'enqueue returns status pending');
CALL tap.query_is('SELECT job_id = (SELECT MIN(id) FROM partman.part_async_queue) FROM partman.partman_result', '1', 'enqueue returns the job id');
CALL tap.query_is('SELECT CONCAT(table_schema, ''.'', table_name, '' '', status, '' '', runs, '' '', COALESCE(finished_at, ''NULL'')) FROM partman.part_async_queue',
                  't.a pending 0 NULL', 'the job is queued, not started');
CALL tap.partition_rows_is('t', 'a', 'pmax', 30, 'rows still in pmax before the run');

-- refusals
CALL tap.throws_ok('CALL partman.partition_data_async(''t.a'', NULL)', '^partman: async job [0-9]+ is already pending or running for this table', 'second job for the same table refused');
CALL tap.throws_ok('CALL partman.partition_data_async(''t.nope'', NULL)', '^partman: not managed: t.nope', 'unmanaged table refused');
CALL tap.throws_ok('CALL partman.partition_data_async(NULL, NULL)', '^partman: not managed: NULL', 'NULL table refused');
CREATE TABLE t.o (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.o', 'created_at', '1 day', '{"premake": 1}');
CALL tap.throws_ok('CALL partman.partition_data_async(''t.o'', ''[1, 2]'')', '^partman: options must be a JSON object', 'options that are not an object refused');
CALL tap.throws_ok('CALL partman.partition_data_async(''t.o'', ''{"delete_source": true}'')', '^partman: unknown option delete_source', 'option of the source mode refused');
CALL tap.throws_ok('CALL partman.partition_data_async(''t.o'', ''{"batch_size": "many"}'')', '^partman: option batch_size must be an integer', 'bad option value refused');
CALL tap.throws_ok('CALL partman.partition_data_async(''t.o'', ''{"method": "other"}'')', '^partman: option method must be', 'bad method refused');
CALL tap.throws_ok('CALL partman.partition_data_async(''t.o'', ''{"stage_table": "s1"}'')', '^partman: option stage_table needs a pmax drain with option method stage', 'stage_table without method stage refused at enqueue');
CALL tap.throws_ok('CALL partman.partition_data_async(''t.o'', ''{"method": "stage", "stage_table": 5}'')', '^partman: option stage_table must be a table name of 1 to 64 characters', 'bad stage_table refused at enqueue');
CALL tap.throws_ok('CALL partman.partition_data_async(''t.o'', ''{"allow_triggers": true}'')', '^partman: option allow_triggers needs a pmax drain with option method stage', 'allow_triggers without method stage refused at enqueue');
UPDATE partman.part_config SET partition_method = 'range_columns_custom' WHERE table_schema = 't' AND table_name = 'o';
CALL tap.throws_ok('CALL partman.partition_data_async(''t.o'', ''{"method": "stage"}'')', '^partman: option method stage is not supported with time_encoder and time_decoder', 'method stage with a custom encoder refused at enqueue');
UPDATE partman.part_config SET partition_method = 'range_columns' WHERE table_schema = 't' AND table_name = 'o';
UPDATE partman.part_config SET has_pmax = 0 WHERE table_schema = 't' AND table_name = 'o';
CALL tap.throws_ok('CALL partman.partition_data_async(''t.o'', NULL)', '^partman: the table has no pmax partition', 'a table without pmax refused at enqueue');
UPDATE partman.part_config SET has_pmax = 1 WHERE table_schema = 't' AND table_name = 'o';
UPDATE partman.part_config SET undo_in_progress = 1 WHERE table_schema = 't' AND table_name = 'o';
CALL tap.throws_ok('CALL partman.partition_data_async(''t.o'', NULL)', '^partman: undo_partition_proc has not finished on this table', 'a table with undo_in_progress refused at enqueue');
UPDATE partman.part_config SET undo_in_progress = 0 WHERE table_schema = 't' AND table_name = 'o';
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_async_queue', '1', 'refused calls queued nothing');
CALL tap.query_is('SELECT IS_FREE_LOCK(''partman.async_queue'')', '1', 'the enqueue lock is released after a refusal');

-- the worker: one job, one run
CALL tap.lives_ok('CALL partman.partition_data_async_run()', 'run the worker');
CALL tap.query_is('SELECT status FROM partman.part_async_queue WHERE id = 1', 'done', 'job done');
CALL tap.query_is('SELECT started_at IS NOT NULL AND finished_at IS NOT NULL FROM partman.part_async_queue WHERE id = 1', '1', 'started_at and finished_at set');
CALL tap.query_is('SELECT runs FROM partman.part_async_queue WHERE id = 1', '1', 'one run');
CALL tap.partition_rows_is('t', 'a', 'pmax', 0, 'pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.a', '30', 'no row lost');
CALL tap.has_partition('t', 'a', 'p20261219', 'partition of the last row');
CALL tap.partition_rows_is('t', 'a', 'p20261120', 1, 'first row in its day');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''a'' AND message LIKE ''async job 1 %''', '3', 'queued, run started and done are logged');
CALL tap.query_is('SELECT IS_FREE_LOCK(''partman.async_worker'')', '1', 'the worker lock is released');

-- a run that stops early leaves the job pending; the next runs resume it
CREATE TABLE t.b (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.b', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.b SELECT n, TIMESTAMP('2026-11-19 06:00:00') + INTERVAL n DAY
  FROM (SELECT d1.N + d2.N * 10 + 1 AS n FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) d1,
                                          (SELECT 0 N UNION SELECT 1) d2) x WHERE n <= 12;
CALL partman.partition_data_async('t.b', '{"batch_size": 4, "batches": 1}');
CALL tap.lives_ok('CALL partman.partition_data_async_run()', 'first run of a bounded job');
CALL tap.query_is('SELECT CONCAT(status, '' '', runs, '' '', COALESCE(finished_at, ''NULL'')) FROM partman.part_async_queue WHERE table_name = ''b''', 'pending 1 NULL', 'stopped after one batch: pending again');
CALL tap.query_is('SELECT (SELECT COUNT(*) FROM t.b PARTITION (pmax)) BETWEEN 1 AND 8', '1', 'rows remain in pmax');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''b''', '1', 'the drain keeps its position');
CALL partman.partition_data_async_run();
CALL partman.partition_data_async_run();
CALL partman.partition_data_async_run();
CALL partman.partition_data_async_run();
CALL partman.partition_data_async_run();
CALL tap.query_is('SELECT status FROM partman.part_async_queue WHERE table_name = ''b''', 'done', 'resumed to the end: done');
CALL tap.query_is('SELECT runs BETWEEN 2 AND 4 FROM partman.part_async_queue WHERE table_name = ''b''', '1', 'runs counts the ticks that worked on it');
CALL tap.partition_rows_is('t', 'b', 'pmax', 0, 'bounded job: pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.b', '12', 'bounded job: no row lost');

-- an empty queue is a no-op
CALL tap.lives_ok('CALL partman.partition_data_async_run()', 'run with nothing queued');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_async_queue WHERE status IN (''pending'', ''running'')', '0', 'nothing pending or running');

-- cancel
CREATE TABLE t.c (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.c', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.c SELECT n, TIMESTAMP('2026-11-19 06:00:00') + INTERVAL n DAY FROM (SELECT 1 n UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5) x;
CALL partman.partition_data_async('t.c', NULL);
SET @job = (SELECT MAX(id) FROM partman.part_async_queue);
CALL tap.lives_ok('CALL partman.partition_data_async_cancel(@job)', 'cancel a pending job');
CALL tap.query_is('SELECT CONCAT(status, '' '', finished_at IS NOT NULL) FROM partman.part_async_queue WHERE id = @job', 'cancelled 1', 'job cancelled and finished_at set');
CALL partman.partition_data_async_run();
CALL tap.query_is('SELECT CONCAT(status, '' '', runs) FROM partman.part_async_queue WHERE id = @job', 'cancelled 0', 'the worker skips a cancelled job');
CALL tap.partition_rows_is('t', 'c', 'pmax', 5, 'cancelled job moved nothing');
CALL tap.throws_ok('CALL partman.partition_data_async_cancel(@job)', '^partman: async job [0-9]+ is already cancelled', 'cancelling a cancelled job refused');
CALL tap.throws_ok('CALL partman.partition_data_async_cancel(1)', '^partman: async job 1 is already done', 'cancelling a finished job refused');
CALL tap.throws_ok('CALL partman.partition_data_async_cancel(999999)', '^partman: no such async job: 999999', 'cancelling an unknown job refused');

-- a job left running by a worker that died is taken over
CALL partman.partition_data_async('t.c', NULL);
SET @job = (SELECT MAX(id) FROM partman.part_async_queue);
UPDATE partman.part_async_queue SET status = 'running', started_at = NOW(), runs = 1 WHERE id = @job;
CALL tap.throws_ok('CALL partman.partition_data_async(''t.c'', NULL)', '^partman: async job [0-9]+ is already pending or running for this table', 'a running job also blocks a new one');
CALL partman.partition_data_async_run();
CALL tap.query_is('SELECT CONCAT(status, '' '', runs) FROM partman.part_async_queue WHERE id = @job', 'done 2', 'a stale running job is finished by the next tick');
CALL tap.partition_rows_is('t', 'c', 'pmax', 0, 'stale job: pmax empty');

-- a running job can be cancelled
CALL partman.partition_data_async('t.c', NULL);
SET @job = (SELECT MAX(id) FROM partman.part_async_queue);
UPDATE partman.part_async_queue SET status = 'running', started_at = NOW(), runs = 1 WHERE id = @job;
CALL tap.lives_ok('CALL partman.partition_data_async_cancel(@job)', 'cancel a running job');
CALL tap.query_is('SELECT status FROM partman.part_async_queue WHERE id = @job', 'cancelled', 'running job marked cancelled');

-- a job whose procedure fails ends failed; the lock is released and the next job runs
CREATE TABLE t.f (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.f', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.f VALUES (1, '2026-12-01 10:00:00');
CALL partman.partition_data_async('t.f', NULL);
SET @job = (SELECT MAX(id) FROM partman.part_async_queue);
DROP TABLE t.f;
CALL tap.lives_ok('CALL partman.partition_data_async_run()', 'the worker survives a failing job');
CALL tap.query_is('SELECT CONCAT(status, '' '', runs, '' '', finished_at IS NOT NULL) FROM partman.part_async_queue WHERE id = @job', 'failed 1 1', 'job failed with finished_at set');
CALL tap.query_is('SELECT CHAR_LENGTH(message) > 0 FROM partman.part_async_queue WHERE id = @job', '1', 'the error text is stored');
CALL tap.query_is('SELECT IS_FREE_LOCK(''partman.async_worker'')', '1', 'the worker lock is released after a failure');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error'' AND message LIKE ''async job % failed: %''', '1', 'the failure is logged');
CREATE TABLE t.g (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.g', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.g VALUES (1, '2026-12-01 10:00:00');
CALL partman.partition_data_async('t.g', NULL);
SET @job = (SELECT MAX(id) FROM partman.part_async_queue);
CALL partman.partition_data_async_run();
CALL tap.query_is('SELECT status FROM partman.part_async_queue WHERE id = @job', 'done', 'the next job runs after a failure');
CALL tap.partition_rows_is('t', 'g', 'pmax', 0, 'next job: pmax empty');

-- the event exists and is disabled
CALL tap.query_is('SELECT STATUS FROM information_schema.EVENTS WHERE EVENT_SCHEMA = ''partman'' AND EVENT_NAME = ''partition_data_async_event''', 'DISABLED', 'the event is created disabled');
CALL tap.query_is('SELECT CONCAT(INTERVAL_VALUE, '' '', INTERVAL_FIELD) FROM information_schema.EVENTS WHERE EVENT_SCHEMA = ''partman'' AND EVENT_NAME = ''partition_data_async_event''', '1 MINUTE', 'the event runs every minute');

CALL tap.finish();
