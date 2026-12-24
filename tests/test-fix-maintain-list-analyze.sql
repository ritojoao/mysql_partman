-- LIST COLUMNS: analyze targets the partition of the value below MAX(control), not the current one.
CALL tap.plan(2);
SET @partman_quiet = 1;

CREATE TABLE t.l (id INT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.l', 'id', '1', '{"premake": 3, "list": true}');
INSERT INTO t.l (id) VALUES (0), (1), (2);
CALL partman.run_maintenance_table('t.l', 1, FALSE);
CALL tap.log_count_is('t.l', 'analyze', 'ok', 1, 'one analyze');
CALL tap.query_is('SELECT statement FROM partman.part_log WHERE action = ''analyze'' AND table_name = ''l''',
                  'ALTER TABLE `t`.`l` ANALYZE PARTITION `p1`', 'the partition before the one holding MAX(id)');
CALL tap.finish();
