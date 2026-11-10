-- dry run: plan logged, nothing changed
CALL tap.plan(6);

CREATE TABLE t.dry (id INT NOT NULL PRIMARY KEY);
CALL tap.lives_ok('CALL partman.create_parent(''t.dry'', ''id'', ''id'', ''10'', 1)', 'create_parent');
UPDATE partman.part_config SET premake = 3 WHERE table_name = 'dry';
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.dry'', TRUE)', 'dry run');
CALL tap.partitions_are('t', 'dry', 'p0,p10,pmax', 'layout unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dry''
                     AND status = ''dry_run'' AND statement LIKE ''%REORGANIZE PARTITION pmax%''',
                  '1', 'statement logged');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.dry'', FALSE)', 'real run');
CALL tap.partitions_are('t', 'dry', 'p0,p10,p20,p30,pmax', 'layout applied');

CALL tap.finish();
