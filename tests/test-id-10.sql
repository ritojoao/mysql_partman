-- id, interval 1000, premake 2, retention by EXCHANGE into archive tables
CALL tap.plan(13);

CREATE TABLE t.items (id BIGINT NOT NULL, note VARCHAR(20), PRIMARY KEY (id));
CALL tap.lives_ok('CALL partman.create_parent(''t.items'', ''id'', ''id'', ''1000'', 2)', 'create_parent');
CALL tap.partitions_are('t', 'items', 'p0,p1000,p2000,pmax', 'initial layout');
CALL tap.partition_bound_is('t', 'items', 'p2000', '3000', 'bound');

SET cte_max_recursion_depth = 10000;
INSERT INTO t.items (id) WITH RECURSIVE s (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM s WHERE n < 1500) SELECT n FROM s;
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.items'', NULL, FALSE)', 'maintenance at max(id) 1500');
CALL tap.partitions_are('t', 'items', 'p0,p1000,p2000,p3000,pmax', 'premake from max(id)');

UPDATE partman.part_config SET retention = '2000', retention_keep_table = 1 WHERE table_name = 'items';
INSERT INTO t.items (id) WITH RECURSIVE s (n) AS (SELECT 1501 UNION ALL SELECT n + 1 FROM s WHERE n < 5500) SELECT n FROM s;
CALL tap.partition_rows_is('t', 'items', 'pmax', 1501, 'rows past 4000 in pmax');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.items'', NULL, FALSE)', 'maintenance at max(id) 5500');
CALL tap.log_count_is('t.items', NULL, 'alert', 1, 'pmax alert');
CALL tap.partitions_are('t', 'items', 'p3000,p4000,p5000,p6000,p7000,pmax', 'layout after premake and retention');
CALL tap.partition_rows_is('t', 'items', 'pmax', 0, 'pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.items', '2501', 'rows left');
CALL tap.query_is('SELECT GROUP_CONCAT(CONCAT(x.TABLE_NAME, '':'', p.PARTITION_NAME IS NULL) ORDER BY x.TABLE_NAME)
                     FROM information_schema.TABLES x JOIN information_schema.PARTITIONS p USING (TABLE_SCHEMA, TABLE_NAME)
                    WHERE x.TABLE_SCHEMA = ''t'' AND x.TABLE_NAME REGEXP ''^items_p[0-9]+$''',
                  'items_p0:1,items_p1000:1,items_p2000:1', 'archive tables');
CALL tap.query_is('SELECT CONCAT_WS('','', (SELECT COUNT(*) FROM t.items_p0), (SELECT COUNT(*) FROM t.items_p1000),
                                    (SELECT COUNT(*) FROM t.items_p2000))',
                  '999,1000,1000', 'archived rows');

CALL tap.finish();
