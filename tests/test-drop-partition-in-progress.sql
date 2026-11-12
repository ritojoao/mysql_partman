-- drop_partition_time, partition_gap_fill and create_partition_time (real runs) refuse a table where
-- partition_data_proc or undo_partition_proc is unfinished (the flags), like maintenance skips it; the dry
-- runs of drop_partition_time and partition_gap_fill refuse it too. The data lock is free afterwards.
-- Also: pmax_repair_max_rows at the BIGINT UNSIGNED maximum is clamped, so the row-limit probe does not overflow.
-- Plan: 15 assertions.
CALL tap.plan(15);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.ip (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL,
  PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.ip', 'created_at', 'time', '1 day', 3);
SET @ipid = (SELECT id FROM partman.part_config WHERE table_schema = 't' AND table_name = 'ip');
SET @ipparts = (SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'ip');

-- undo_in_progress
UPDATE partman.part_config SET undo_in_progress = 1 WHERE id = @ipid;
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.ip'', ''1 day'', 0, NULL, 0)',
                   '^partman: partition_data_proc or undo_partition_proc has not finished on this table', 'drop_partition_time refused while undo is unfinished');
CALL tap.throws_ok('CALL partman.partition_gap_fill(''t.ip'', 0)',
                   '^partman: partition_data_proc or undo_partition_proc has not finished on this table', 'partition_gap_fill refused while undo is unfinished');
CALL tap.throws_ok('CALL partman.create_partition_time(''t.ip'', ''2026-11-20 00:00:00'')',
                   '^partman: partition_data_proc or undo_partition_proc has not finished on this table', 'create_partition_time refused while undo is unfinished');
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.ip'', ''1 day'', 0, NULL, 1)',
                   '^partman: partition_data_proc or undo_partition_proc has not finished on this table', 'dry run of drop_partition_time refused too');
CALL tap.throws_ok('CALL partman.partition_gap_fill(''t.ip'', 1)',
                   '^partman: partition_data_proc or undo_partition_proc has not finished on this table', 'dry run of partition_gap_fill refused too');

-- partition_data_in_progress
UPDATE partman.part_config SET undo_in_progress = 0, partition_data_in_progress = 1 WHERE id = @ipid;
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.ip'', ''1 day'', 0, NULL, 0)',
                   '^partman: partition_data_proc or undo_partition_proc has not finished on this table', 'drop_partition_time refused while partition_data_proc is unfinished');
CALL tap.throws_ok('CALL partman.partition_gap_fill(''t.ip'', 0)',
                   '^partman: partition_data_proc or undo_partition_proc has not finished on this table', 'partition_gap_fill refused while partition_data_proc is unfinished');
CALL tap.throws_ok('CALL partman.create_partition_time(''t.ip'', ''2026-11-20 00:00:00'')',
                   '^partman: partition_data_proc or undo_partition_proc has not finished on this table', 'create_partition_time refused while partition_data_proc is unfinished');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ip''', @ipparts, 'no partition was added or dropped');
CALL tap.query_is(CONCAT('SELECT IS_FREE_LOCK(''partman_data_', @ipid, ''') + IS_FREE_LOCK(''partman.maintenance'')'), '2', 'both locks are free after the refusals');

-- flags clear: the calls work
UPDATE partman.part_config SET partition_data_in_progress = 0 WHERE id = @ipid;
CALL tap.lives_ok('CALL partman.create_partition_time(''t.ip'', ''2026-11-20 00:00:00'')', 'create_partition_time works with the flags clear');
CALL tap.lives_ok('CALL partman.partition_gap_fill(''t.ip'', 0)', 'partition_gap_fill works with the flags clear');
CALL tap.query_is(CONCAT('SELECT IS_FREE_LOCK(''partman_data_', @ipid, ''') + IS_FREE_LOCK(''partman.maintenance'')'), '2', 'both locks are free after the runs');

-- pmax_repair_max_rows at the maximum: the probe is clamped, no error 1690
UPDATE partman.part_config SET pmax_repair_max_rows = 18446744073709551615 WHERE id = @ipid;
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.ip'', NULL, 0)', 'run_maintenance_table with pmax_repair_max_rows at the maximum');
CALL tap.lives_ok('CALL partman.partition_gap_fill(''t.ip'', 1)', 'dry run of partition_gap_fill with pmax_repair_max_rows at the maximum');

DELETE FROM partman.part_config WHERE id = @ipid;
DROP TABLE t.ip;
CALL tap.finish();
