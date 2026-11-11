-- Fixes of review round 6: the async worker picks the pending job with the fewest runs first, a failed job is not
-- picked again and the worker lock is free after it, partition_data_proc and undo_partition_proc refuse while the
-- other one has not finished, a time_decoder that returns NULL for a row value fails at creation, and adoption
-- with a custom text encoder compares bounds byte by byte (a bound that differs only in case is refused).
-- Plan: 14 assertions.
CALL tap.plan(14);
SET SESSION time_zone = '+00:00';
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');
DELETE FROM partman.part_config WHERE table_schema = 'tr6';
DROP DATABASE IF EXISTS tr6;
CREATE DATABASE tr6;

-- fairness: the older job has more runs, so the newer one goes first
CREATE TABLE t.a (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.a', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.a VALUES (1, '2026-11-20 10:00:00');
CREATE TABLE t.b (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.b', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.b VALUES (1, '2026-11-20 10:00:00');
CALL partman.partition_data_async('t.a', NULL);
SET @job_a = (SELECT MAX(id) FROM partman.part_async_queue);
CALL partman.partition_data_async('t.b', NULL);
SET @job_b = (SELECT MAX(id) FROM partman.part_async_queue);
UPDATE partman.part_async_queue SET runs = 3 WHERE id = @job_a;
CALL tap.lives_ok('CALL partman.partition_data_async_run()', 'fairness: first worker run');
CALL tap.query_is('SELECT status FROM partman.part_async_queue WHERE id = @job_b', 'done', 'fairness: the job with fewer runs ran first');
CALL tap.query_is('SELECT CONCAT(status, '' '', runs) FROM partman.part_async_queue WHERE id = @job_a', 'pending 3', 'fairness: the job with more runs waits');
CALL tap.lives_ok('CALL partman.partition_data_async_run()', 'fairness: second worker run');
CALL tap.query_is('SELECT status FROM partman.part_async_queue WHERE id = @job_a', 'done', 'fairness: the waiting job runs next');

-- a failed job is not picked again; the worker lock is free after it
CREATE TABLE t.f (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.f', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.f VALUES (1, '2026-12-01 10:00:00');
CALL partman.partition_data_async('t.f', NULL);
SET @job_f = (SELECT MAX(id) FROM partman.part_async_queue);
DROP TABLE t.f;
CALL partman.partition_data_async_run();
CALL tap.query_is('SELECT status FROM partman.part_async_queue WHERE id = @job_f', 'failed', 'the job failed');
CALL tap.lives_ok('CALL partman.partition_data_async_run()', 'a later worker run with only a failed job');
CALL tap.query_is('SELECT CONCAT(status, '' '', runs) FROM partman.part_async_queue WHERE id = @job_f', 'failed 1', 'the failed job is not run again');
CALL tap.query_is('SELECT IS_FREE_LOCK(''partman.async_worker'')', '1', 'the worker lock is free');
DELETE FROM partman.part_config WHERE table_schema = 't' AND table_name = 'f';

-- each of partition_data_proc and undo_partition_proc refuses while the other has not finished
UPDATE partman.part_config SET undo_in_progress = 1 WHERE table_schema = 't' AND table_name = 'a';
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.a'', NULL, NULL)',
                   '^partman: undo_partition_proc has not finished on this table', 'partition_data_proc refuses during an undo');
UPDATE partman.part_config SET undo_in_progress = 0, partition_data_in_progress = 1 WHERE table_schema = 't' AND table_name = 'a';
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.a'', NULL, NULL)',
                   '^partman: partition_data_proc has not finished on this table', 'undo_partition_proc refuses during a partition_data_proc');
UPDATE partman.part_config SET partition_data_in_progress = 0 WHERE table_schema = 't' AND table_name = 'a';

-- a time_decoder that returns NULL for a value of the table fails at creation
CREATE FUNCTION tr6.snow_enc(p_t DATETIME) RETURNS BIGINT DETERMINISTIC NO SQL
  RETURN TIMESTAMPDIFF(SECOND, '2020-01-01 00:00:00', p_t) * 4194304;
CREATE FUNCTION tr6.null_dec(p_v BIGINT) RETURNS DATETIME DETERMINISTIC NO SQL
  RETURN IF(p_v >= 9000000000000000000, NULL, TIMESTAMPADD(SECOND, p_v DIV 4194304, '2020-01-01 00:00:00'));
CREATE TABLE tr6.t_null (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL, PRIMARY KEY (id, ts));
INSERT INTO tr6.t_null (ts) VALUES (tr6.snow_enc('2026-11-10 00:00:00')), (9000000000000000000);
CALL tap.throws_ok('CALL partman.create_partition(''tr6.t_null'', ''ts'', ''1 day'', ''{"dry_run": true, "time_encoder": "tr6.snow_enc", "time_decoder": "tr6.null_dec"}'')',
                   'time_decoder returned NULL', 'a NULL from time_decoder fails');

-- adoption with a base 36 text encoder (upper case): a bound in lower case is refused
CREATE FUNCTION tr6.b36_enc(p_t DATETIME) RETURNS VARCHAR(12) DETERMINISTIC NO SQL
  RETURN LPAD(CONV(TIMESTAMPDIFF(SECOND, '1970-01-01 00:00:00', p_t), 10, 36), 8, '0');
CREATE FUNCTION tr6.b36_dec(p_v VARCHAR(12)) RETURNS DATETIME DETERMINISTIC NO SQL
  RETURN TIMESTAMPADD(SECOND, CAST(CONV(p_v, 36, 10) AS UNSIGNED), '1970-01-01 00:00:00');
-- 2026-11-11 00:00 UTC is 00TOB9C0 in base 36
CREATE TABLE tr6.t_up (id BIGINT NOT NULL AUTO_INCREMENT, ts VARCHAR(12) NOT NULL, PRIMARY KEY (id, ts))
  PARTITION BY RANGE COLUMNS (ts) (
    PARTITION p1 VALUES LESS THAN ('00TOB9C0'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.lives_ok('CALL partman.create_partition(''tr6.t_up'', ''ts'', ''1 day'', ''{"dry_run": true, "time_encoder": "tr6.b36_enc", "time_decoder": "tr6.b36_dec"}'')',
                  'adoption accepts the bound in the case the encoder gives');
CREATE TABLE tr6.t_low (id BIGINT NOT NULL AUTO_INCREMENT, ts VARCHAR(12) NOT NULL, PRIMARY KEY (id, ts))
  PARTITION BY RANGE COLUMNS (ts) (
    PARTITION p1 VALUES LESS THAN ('00tob9c0'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.create_partition(''tr6.t_low'', ''ts'', ''1 day'', ''{"time_encoder": "tr6.b36_enc", "time_decoder": "tr6.b36_dec"}'')',
                   'does not match time_encoder', 'adoption refuses a bound that differs only in case');

DELETE FROM partman.part_config WHERE table_schema = 'tr6';
DROP DATABASE IF EXISTS tr6;
SET SESSION time_zone = SYSTEM;
CALL tap.finish();
