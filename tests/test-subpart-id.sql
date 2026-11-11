-- SUBPARTITION BY HASH on an id table: create, premake, retention (DROP), views
CALL tap.plan(14);
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');
CALL tap.set_recursion_depth(10000);

CREATE TABLE t.items (id BIGINT NOT NULL, note VARCHAR(20), PRIMARY KEY (id));
CALL partman.create_partition('t.items', 'id', '1000',
  '{"premake": 2, "sub_partition_method": "hash", "sub_partition_expr": "id", "sub_partitions": 2}');
CALL tap.partitions_are('t', 'items', 'p0,p1000,p2000,pmax', 'partitions');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''items''',
                  '8', '4 partitions of 2 subpartitions');

INSERT INTO t.items (id) WITH RECURSIVE s (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM s WHERE n < 2500) SELECT n FROM s;
CALL tap.partition_rows_is('t', 'items', 'p0', 999, 'rows of p0 (1..999)');
CALL tap.partition_rows_is('t', 'items', 'p2000', 501, 'rows of p2000 (2000..2500)');
ANALYZE TABLE t.items;
CALL tap.query_is('SELECT table_rows FROM partman.partitions WHERE table_name = ''items'' AND partition_name = ''p1000''',
                  '1000', 'partitions view sums the subpartitions');

CALL partman.run_maintenance_table('t.items', NULL, FALSE);
CALL tap.partitions_are('t', 'items', 'p0,p1000,p2000,p3000,p4000,pmax', 'premake from MAX(id) = 2500');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''items''',
                  '12', 'subpartitions follow');

INSERT INTO t.items (id) WITH RECURSIVE s (n) AS (SELECT 2501 UNION ALL SELECT n + 1 FROM s WHERE n < 4500) SELECT n FROM s;
UPDATE partman.part_config SET retention = '2000', retention_keep_table = 0 WHERE table_name = 'items';
CALL partman.run_maintenance_table('t.items', NULL, FALSE);
CALL tap.partitions_are('t', 'items', 'p2000,p3000,p4000,p5000,p6000,pmax', 'p0 and p1000 dropped');
CALL tap.query_is('SELECT COUNT(*) FROM t.items', '2501', 'rows 2000..4500 left');

CALL tap.lives_ok('CALL partman.create_partition_id(''t.items'', 8000)', 'create_partition_id');
CALL tap.has_partition('t', 'items', 'p7000', 'partitions up to the id asked for');
CALL tap.lives_ok('CALL partman.drop_partition_id(''t.items'', 1000, 0, NULL, FALSE)', 'drop_partition_id');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''items'' AND status = ''error''', '0', 'no errors logged');
SELECT CAST(8192 - 2 * COUNT(*) AS CHAR) INTO @want FROM information_schema.PARTITIONS
 WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'items' AND SUBPARTITION_ORDINAL_POSITION = 1;
CALL tap.query_is('SELECT partitions_left FROM partman.status WHERE table_name = ''items''', @want,
                  'status: limit counts subpartitions');

CALL tap.finish();
