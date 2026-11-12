-- a dry run logs a table skipped for an unfinished partition_data_proc / undo_partition_proc, so the plan shows why
-- the table does nothing (the result set itself is checked in shell/test-dry-run-resultset.sh)
CALL tap.plan(6);

CREATE TABLE t.sk (id INT NOT NULL PRIMARY KEY);
CALL partman.create_parent('t.sk', 'id', 'id', '10', 1);
UPDATE partman.part_config SET partition_data_in_progress = 1 WHERE table_name = 'sk';

CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.sk'', NULL, 1)', 'dry run of a table with partition_data_in_progress');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''sk'' AND action = ''maintenance''
                     AND status = ''skipped'' AND message LIKE ''table skipped: partition_data_proc%'' AND run_id IS NOT NULL',
                  '1', 'one skipped row with a run_id');
CALL tap.partitions_are('t', 'sk', 'p0,p10,pmax', 'layout unchanged');

UPDATE partman.part_config SET partition_data_in_progress = 0, undo_in_progress = 1 WHERE table_name = 'sk';
CALL tap.lives_ok('CALL partman._run_maintenance(''t.sk'', NULL, 1, 0, NULL)', 'dry run with undo_in_progress');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''sk'' AND status = ''skipped''
                     AND message LIKE ''table skipped: undo_partition_proc%''', '1', 'skipped row names undo_partition_proc');
CALL tap.query_is('SELECT maintenance_last_run IS NULL FROM partman.part_config WHERE table_name = ''sk''', '1', 'maintenance_last_run untouched');

CALL tap.finish();
