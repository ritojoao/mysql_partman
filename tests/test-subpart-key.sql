-- SUBPARTITION BY KEY(columns) on a time table: create, premake, retention, views, refusals
CALL tap.plan(19);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

CREATE TABLE t.k (id BIGINT NOT NULL, d DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, d));
CALL partman.create_partition('t.k', 'd', '1 day',
  '{"premake": 1, "sub_partition_method": "key", "sub_partition_expr": "id", "sub_partitions": 3}');
CALL tap.partitions_are('t', 'k', 'p20261110,p20261111,pmax', 'partitions');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''k''',
                  '9', '3 partitions of 3 subpartitions');
CALL tap.query_is('SELECT DISTINCT SUBPARTITION_METHOD FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''k''',
                  'KEY', 'subpartition method');
CALL tap.query_is('SELECT CONCAT_WS('','', sub_partition_method, sub_partitions) FROM partman.part_config WHERE table_name = ''k''',
                  'key,3', 'recorded in part_config');

INSERT INTO t.k (id, d) VALUES (1, '2026-11-10 08:00:00'), (2, '2026-11-10 08:00:00'), (3, '2026-11-10 08:00:00'),
  (4, '2026-11-10 08:00:00'), (5, '2026-11-11 08:00:00');
CALL tap.partition_rows_is('t', 'k', 'p20261110', 4, 'rows of the first day');
CALL tap.partition_rows_is('t', 'k', 'p20261111', 1, 'rows of the second day');

ANALYZE TABLE t.k;
CALL tap.query_is('SELECT COUNT(*) FROM partman.partitions WHERE table_name = ''k''', '3', 'partitions view: one row per partition');
CALL tap.query_is('SELECT partitions_left FROM partman.status WHERE table_name = ''k''', '8183', 'status: limit counts subpartitions');

CALL tap.set_now('2026-11-12 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.k'', NULL, FALSE)', 'maintenance');
CALL tap.partitions_are('t', 'k', 'p20261110,p20261111,p20261112,p20261113,pmax', 'premake');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''k''',
                  '15', 'new partitions have 3 subpartitions');
CALL tap.query_is('SELECT COUNT(*) FROM t.k', '5', 'no row lost');

UPDATE partman.part_config SET retention = '1 day', retention_keep_table = 0 WHERE table_name = 'k';
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.k'', NULL, FALSE)', 'maintenance with retention');
CALL tap.partitions_are('t', 'k', 'p20261111,p20261112,p20261113,pmax', 'expired partitions dropped');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''k'' AND status = ''error''', '0', 'no errors logged');

CALL tap.lives_ok('CALL partman.dump_partitioned_table_definition(''t.k'')', 'dump runs');
CALL tap.query_is('SELECT statement LIKE ''%SUBPARTITION BY KEY(`id`) SUBPARTITIONS 3 (PARTITION %'' FROM partman.partman_result WHERE kind = ''partition_by''',
                  '1', 'dump: KEY subpartitioning');

CREATE TABLE t.k2 (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d));
CALL tap.throws_ok('CALL partman.create_partition(''t.k2'', ''d'', ''1 day'', ''{"sub_partition_method": "key", "sub_partition_expr": "nope", "sub_partitions": 2}'')',
                   '^partman: ', 'unknown key column');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''k2''', '0', 'nothing registered');

CALL tap.finish();
