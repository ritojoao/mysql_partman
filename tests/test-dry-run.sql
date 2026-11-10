-- dry run: plan logged, nothing changed
CALL tap.plan(9);

CREATE TABLE t.dry (id INT NOT NULL PRIMARY KEY);
CALL tap.lives_ok('CALL partman.create_parent(''t.dry'', ''id'', ''id'', ''10'', 1)', 'create_parent');
UPDATE partman.part_config SET premake = 3 WHERE table_name = 'dry';
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.dry'', NULL, TRUE)', 'dry run');
CALL tap.query_is('SELECT maintenance_last_run IS NULL FROM partman.part_config WHERE table_name = ''dry''', '1', 'dry run does not touch maintenance_last_run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dry'' AND status = ''dry_run'' AND run_id IS NOT NULL', '1', 'dry_run row carries a run_id');
CALL tap.partitions_are('t', 'dry', 'p0,p10,pmax', 'layout unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dry''
                     AND status = ''dry_run'' AND statement LIKE ''%REORGANIZE PARTITION pmax%''',
                  '1', 'statement logged');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.dry'', NULL, FALSE)', 'real run');
CALL tap.partitions_are('t', 'dry', 'p0,p10,p20,p30,pmax', 'layout applied');
CALL tap.query_is('SELECT maintenance_last_run IS NOT NULL FROM partman.part_config WHERE table_name = ''dry''', '1', 'real run sets maintenance_last_run');

CALL tap.finish();
