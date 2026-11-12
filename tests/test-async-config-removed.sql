-- A table that leaves part_config (config_cleanup, undo_partition) takes its pending or running async job
-- with it: the job is cancelled, and partition_data_async works again after the table is registered again.
-- Plan: 8 assertions.
CALL tap.plan(8);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.acr (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.acr', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.acr VALUES (1, '2026-12-01 10:00:00');

-- config_cleanup: a pending job
CALL partman.partition_data_async('t.acr', NULL);
SET @acr1 = (SELECT MAX(id) FROM partman.part_async_queue);
CALL partman.config_cleanup('t.acr');
CALL tap.query_is(CONCAT('SELECT CONCAT(status, '' '', finished_at IS NOT NULL, '' '', message) FROM partman.part_async_queue WHERE id = ', @acr1),
                  'cancelled 1 table no longer managed', 'config_cleanup cancels a pending job');

-- registered again: a new job is accepted and drains the new configuration
CALL partman.create_partition('t.acr', 'created_at', '1 day', '{"premake": 1}');
CALL tap.lives_ok('CALL partman.partition_data_async(''t.acr'', NULL)', 'a new job is accepted after re-registration');
SET @acr2 = (SELECT MAX(id) FROM partman.part_async_queue);
CALL tap.query_is(CONCAT('SELECT status FROM partman.part_async_queue WHERE id = ', @acr1), 'cancelled', 'the old job stays cancelled');

-- undo_partition: a running job
UPDATE partman.part_async_queue SET status = 'running', started_at = NOW(), runs = 1 WHERE id = @acr2;
CALL partman.undo_partition('t.acr', NULL);
CALL tap.query_is(CONCAT('SELECT CONCAT(status, '' '', message) FROM partman.part_async_queue WHERE id = ', @acr2),
                  'cancelled table no longer managed', 'undo_partition cancels a running job');
-- create_partition refuses a table that has rows: the row stays after the undo, so remove it
DELETE FROM t.acr;

-- undo_partition with keep_config: the table stays managed, its job is not touched
CALL partman.create_partition('t.acr', 'created_at', '1 day', '{"premake": 1}');
CALL partman.partition_data_async('t.acr', NULL);
SET @acr3 = (SELECT MAX(id) FROM partman.part_async_queue);
CALL partman.undo_partition('t.acr', 1);
CALL tap.query_is(CONCAT('SELECT status FROM partman.part_async_queue WHERE id = ', @acr3), 'pending', 'undo_partition with keep_config leaves the job');
UPDATE partman.part_async_queue SET status = 'cancelled', finished_at = NOW() WHERE id = @acr3;

-- a fresh table of the same name, registered again: a job is accepted and drains it
CALL partman.config_cleanup('t.acr');
DROP TABLE t.acr;
CREATE TABLE t.acr (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.acr', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.acr VALUES (1, '2026-12-01 10:00:00');
CALL tap.lives_ok('CALL partman.partition_data_async(''t.acr'', NULL)', 'a job is accepted after the second re-registration');
SET @acr4 = (SELECT MAX(id) FROM partman.part_async_queue);
CALL partman.partition_data_async_run();
CALL tap.query_is(CONCAT('SELECT status FROM partman.part_async_queue WHERE id = ', @acr4), 'done', 'the new job drains the new configuration');
CALL tap.partition_rows_is('t', 'acr', 'pmax', 0, 'pmax of the table is empty');

DROP TABLE t.acr;
CALL tap.finish();
