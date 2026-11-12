-- partition_data_async_cancel on a job whose table left part_config: the cancel is still logged, and the
-- message carries the table name (the part_log row has no config id).
-- Plan: 3 assertions.
CALL tap.plan(3);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.acu (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.acu', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.acu VALUES (1, '2026-11-20 10:00:00');
CALL partman.partition_data_async('t.acu', NULL);
SET @acjob = (SELECT MAX(id) FROM partman.part_async_queue);
DELETE FROM partman.part_config WHERE table_schema = 't' AND table_name = 'acu';

CALL tap.lives_ok(CONCAT('CALL partman.partition_data_async_cancel(', @acjob, ')'), 'cancel works for an unmanaged table');
CALL tap.query_is(CONCAT('SELECT status FROM partman.part_async_queue WHERE id = ', @acjob), 'cancelled', 'the job is cancelled');
CALL tap.query_is('SELECT message LIKE CONCAT(''%'', ''`t`.`acu`'', ''%'') FROM partman.part_log ORDER BY id DESC LIMIT 1', '1', 'the newest part_log message names the table');

DROP TABLE t.acu;
CALL tap.finish();
