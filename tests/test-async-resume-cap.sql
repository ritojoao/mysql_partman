-- Async worker and a job left running by a worker that stopped: taking it over adds 1 to resumes and runs it; a
-- job found running with resumes at 3 is set failed without running; a pending job keeps resumes at 0.
-- Plan: 11 assertions.
CALL tap.plan(11);
SET SESSION time_zone = '+00:00';
CALL tap.set_now('2026-11-11 12:00:00');
SET @partman_quiet = 1;

-- a pending job: resumes stays 0
CREATE TABLE t.rc0 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.rc0', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.rc0 VALUES (1, '2026-11-20 10:00:00');
CALL partman.partition_data_async('t.rc0', NULL);
SET @job0 = (SELECT MAX(id) FROM partman.part_async_queue);
CALL partman.partition_data_async_run();
CALL tap.query_is('SELECT CONCAT(status, '' '', runs, '' '', resumes) FROM partman.part_async_queue WHERE id = @job0', 'done 1 0', 'a pending job runs with resumes 0');

-- a job left running by a worker that stopped: taken over, resumes 1
CREATE TABLE t.rc1 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.rc1', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.rc1 VALUES (1, '2026-11-20 10:00:00');
CALL partman.partition_data_async('t.rc1', NULL);
SET @job1 = (SELECT MAX(id) FROM partman.part_async_queue);
UPDATE partman.part_async_queue SET status = 'running', runs = 1, started_at = '2026-11-11 11:00:00' WHERE id = @job1;
CALL tap.lives_ok('CALL partman.partition_data_async_run()', 'worker takes over a running job');
CALL tap.query_is('SELECT CONCAT(status, '' '', runs, '' '', resumes) FROM partman.part_async_queue WHERE id = @job1', 'done 2 1', 'the job ran, runs 2 and resumes 1');
CALL tap.query_is('SELECT COUNT(*) FROM t.rc1 PARTITION (pmax)', '0', 'pmax of the taken over table is empty');
CALL tap.query_is(CONCAT('SELECT COUNT(*) FROM partman.part_log WHERE message = ''async job ', @job1, ' run started (taken over from a worker that stopped during the run)'''),
                  '1', 'the log says the job was taken over');

-- a job found running with resumes at 3: failed, not run
CREATE TABLE t.rc3 (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.rc3', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.rc3 VALUES (1, '2026-11-20 10:00:00');
CALL partman.partition_data_async('t.rc3', NULL);
SET @job3 = (SELECT MAX(id) FROM partman.part_async_queue);
UPDATE partman.part_async_queue SET status = 'running', runs = 4, resumes = 3 WHERE id = @job3;
CALL tap.lives_ok('CALL partman.partition_data_async_run()', 'worker run on a job taken over 3 times');
CALL tap.query_is('SELECT CONCAT(status, '' '', runs, '' '', resumes) FROM partman.part_async_queue WHERE id = @job3', 'failed 4 3', 'the job failed without a new run');
CALL tap.query_is('SELECT message LIKE ''a worker stopped during this job 4 times%'' FROM partman.part_async_queue WHERE id = @job3', '1', 'message says why');
CALL tap.query_is('SELECT COUNT(*) FROM t.rc3 PARTITION (pmax)', '1', 'the row stays in pmax');
CALL tap.query_is(CONCAT('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error'' AND message = ''async job ', @job3, ' failed: a worker stopped during it 4 times'''),
                  '1', 'the failure is logged');
CALL tap.query_is('SELECT IS_FREE_LOCK(''partman.async_worker'')', '1', 'the worker lock is free');

DELETE FROM partman.part_config WHERE table_schema = 't' AND table_name IN ('rc0', 'rc1', 'rc3');
DROP TABLE t.rc0, t.rc1, t.rc3;
SET SESSION time_zone = SYSTEM;
CALL tap.finish();
