-- SUBPARTITION BY HASH(expr) SUBPARTITIONS n on a time table: create, premake, rows per partition and
-- subpartition, retention, manual operations, views, dump, undo and the refusals
CALL tap.plan(57);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

CREATE TABLE t.h (id BIGINT NOT NULL, d DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, d));
CALL partman.create_partition('t.h', 'd', '1 day',
  '{"premake": 2, "sub_partition_method": "hash", "sub_partition_expr": "id", "sub_partitions": 4}');
CALL tap.partitions_are('t', 'h', 'p20261110,p20261111,p20261112,pmax', 'partitions, not subpartitions');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''h''',
                  '16', '4 partitions of 4 subpartitions');
CALL tap.query_is('SELECT DISTINCT SUBPARTITION_METHOD FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''h''',
                  'HASH', 'subpartition method');
CALL tap.query_is('SELECT CONCAT_WS('','', sub_partition_method, sub_partition_expr, sub_partitions, retention_keep_table)
                     FROM partman.part_config WHERE table_name = ''h''', 'hash,id,4,0',
                  'recorded in part_config; retention_keep_table defaults to 0');
CALL tap.query_is('SELECT GROUP_CONCAT(SUBPARTITION_NAME ORDER BY SUBPARTITION_ORDINAL_POSITION)
                     FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''h'' AND PARTITION_NAME = ''p20261110''',
                  'p20261110sp0,p20261110sp1,p20261110sp2,p20261110sp3', 'default subpartition names');

-- rows per partition and per subpartition: HASH(id) is id MOD 4
INSERT INTO t.h (id, d) VALUES (1, '2026-11-10 08:00:00'), (2, '2026-11-10 08:00:00'), (3, '2026-11-10 08:00:00'),
  (4, '2026-11-10 08:00:00'), (5, '2026-11-10 08:00:00'), (6, '2026-11-10 08:00:00'), (7, '2026-11-10 08:00:00'),
  (8, '2026-11-10 08:00:00'), (1, '2026-11-11 09:00:00'), (2, '2026-11-11 09:00:00'), (3, '2026-11-11 09:00:00');
CALL tap.partition_rows_is('t', 'h', 'p20261110', 8, 'rows of the first day');
CALL tap.partition_rows_is('t', 'h', 'p20261111', 3, 'rows of the second day');
CALL tap.partition_rows_is('t', 'h', 'pmax', 0, 'pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.h PARTITION (p20261110sp0)', '2', 'two rows in subpartition 0');
CALL tap.query_is('SELECT COUNT(*) FROM t.h PARTITION (p20261110sp3)', '2', 'two rows in subpartition 3');

-- views: one row per partition, figures summed over the subpartitions
ANALYZE TABLE t.h;
CALL tap.query_is('SELECT COUNT(*) FROM partman.partitions WHERE table_name = ''h''', '4', 'partitions view: one row per partition');
CALL tap.query_is('SELECT GROUP_CONCAT(partition_name ORDER BY `position`) FROM partman.partitions WHERE table_name = ''h''',
                  'p20261110,p20261111,p20261112,pmax', 'partitions view names');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.partitions WHERE table_name = ''h'' AND partition_name = ''p20261111''',
                  '2026-11-11 00:00:00 / 2026-11-12 00:00:00', 'partitions view bounds');
CALL tap.query_is('SELECT table_rows > 0 AND data_bytes > 0 FROM partman.partitions WHERE table_name = ''h'' AND partition_name = ''p20261110''',
                  '1', 'partitions view sums rows and bytes');
CALL tap.query_is('SELECT CONCAT(`partitions`, '' '', premade, '' '', partitions_left) FROM partman.status WHERE table_name = ''h''',
                  '4 2 8176', 'status view: partitions, premade, limit counted in subpartitions');
CALL tap.lives_ok('CALL partman.show_partitions(''t.h'', ''ASC'')', 'show_partitions runs');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '4', 'show_partitions: one row per partition');

-- premake by REORGANIZE of pmax
CALL tap.set_now('2026-11-12 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.h'', NULL, FALSE)', 'maintenance runs');
CALL tap.partitions_are('t', 'h', 'p20261110,p20261111,p20261112,p20261113,p20261114,pmax', 'premake added two partitions');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''h''',
                  '24', 'every new partition has 4 subpartitions');
CALL tap.query_is('SELECT COUNT(*) FROM t.h', '11', 'no row lost');
CALL tap.partition_rows_is('t', 'h', 'p20261110', 8, 'rows stay where they were');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''h'' AND status = ''error''', '0', 'no errors logged');

-- gap fill has nothing to split
CALL tap.lives_ok('CALL partman.partition_gap_fill(''t.h'', FALSE)', 'gap fill on a subpartitioned table');
CALL tap.partition_count_is('t', 'h', 6, 'gap fill left the partitions as they were');

-- manual create
CALL tap.lives_ok('CALL partman.create_partition_time(''t.h'', ''2026-11-20 00:00:00'')', 'create_partition_time');
CALL tap.partitions_are('t', 'h', 'p20261110,p20261111,p20261112,p20261113,p20261114,p20261115,p20261116,p20261117,p20261118,p20261119,p20261120,pmax',
                        'partitions up to the day asked for');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''h''',
                  '48', '12 partitions of 4 subpartitions');

-- retention by DROP
UPDATE partman.part_config SET retention = '2 day', retention_keep_table = 0 WHERE table_name = 'h';
CALL tap.set_now('2026-11-14 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.h'', NULL, FALSE)', 'maintenance with retention');
CALL tap.partitions_are('t', 'h', 'p20261112,p20261113,p20261114,p20261115,p20261116,p20261117,p20261118,p20261119,p20261120,pmax',
                        'two expired partitions dropped');
CALL tap.query_is('SELECT COUNT(*) FROM t.h', '0', 'their rows went with them');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''h''',
                  '40', 'subpartitions dropped with their partitions');

-- manual drop
CALL tap.throws_ok('CALL partman.drop_partition_time(''t.h'', ''1 day'', 1, NULL, FALSE)',
                   '^partman: p_keep_table needs EXCHANGE', 'manual drop with keep_table 1 is refused');
CALL tap.lives_ok('CALL partman.drop_partition_time(''t.h'', ''1 day'', 0, NULL, FALSE)', 'manual drop');
CALL tap.partitions_are('t', 'h', 'p20261113,p20261114,p20261115,p20261116,p20261117,p20261118,p20261119,p20261120,pmax',
                        'one more partition dropped');

-- keep_table changed by hand: maintenance logs the refusal instead of failing in EXCHANGE
UPDATE partman.part_config SET retention_keep_table = 1 WHERE table_name = 'h';
CALL tap.set_now('2026-11-16 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.h'', NULL, FALSE)', 'maintenance with keep_table 1 on subpartitions');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''h'' AND action = ''retention'' AND status = ''error''',
                  '1', 'the refusal is logged');
CALL tap.has_partition('t', 'h', 'p20261113', 'nothing was dropped');
UPDATE partman.part_config SET retention_keep_table = 0 WHERE table_name = 'h';

-- dump
CALL tap.lives_ok('CALL partman.dump_partitioned_table_definition(''t.h'')', 'dump runs');
CALL tap.query_is('SELECT statement LIKE ''%SUBPARTITION BY HASH(id) SUBPARTITIONS 4 (PARTITION %''
                     FROM partman.partman_result WHERE kind = ''partition_by''', '1', 'dump: PARTITION BY with the subpartitioning');
CALL tap.query_is('SELECT statement NOT LIKE ''%sub_partition%'' FROM partman.partman_result WHERE kind = ''create_partition''',
                  '1', 'dump: the call leaves the subpartitioning to be read from the table');

-- refusals
CREATE TABLE t.h2 (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d));
CALL tap.throws_ok('CALL partman.create_partition(''t.h2'', ''d'', ''1 day'', ''{"sub_partition_method": "hash", "sub_partition_expr": "id", "sub_partitions": 2, "retention_keep_table": true}'')',
                   '^partman: retention_keep_table needs EXCHANGE', 'retention_keep_table true with subpartitions');
CALL tap.throws_ok('CALL partman.create_partition(''t.h2'', ''d'', ''1 day'', ''{"sub_partition_method": "range", "sub_partition_expr": "id", "sub_partitions": 2}'')',
                   '^partman: option sub_partition_method must be', 'only hash and key');
CALL tap.throws_ok('CALL partman.create_partition(''t.h2'', ''d'', ''1 day'', ''{"sub_partition_method": "hash", "sub_partitions": 2}'')',
                   '^partman: option sub_partition_expr must be', 'expression required');
CALL tap.throws_ok('CALL partman.create_partition(''t.h2'', ''d'', ''1 day'', ''{"sub_partition_method": "hash", "sub_partition_expr": "id", "sub_partitions": 0}'')',
                   '^partman: option sub_partitions must be', 'at least one subpartition');
CALL tap.throws_ok('CALL partman.create_partition(''t.h2'', ''d'', ''1 day'', ''{"sub_partition_method": "hash", "sub_partition_expr": "id; DROP", "sub_partitions": 2}'')',
                   '^partman: option sub_partition_expr: only', 'expression characters');
CALL tap.throws_ok('CALL partman.create_partition(''t.h2'', ''d'', ''1 day'', ''{"sub_partition_method": "hash", "sub_partition_expr": "id", "sub_partitions": 1024, "premake": 8}'')',
                   '^partman: more than 8192 partitions and subpartitions', 'the 8192 limit counts subpartitions');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''h2''', '0', 'nothing registered');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''h2'' AND PARTITION_NAME IS NOT NULL',
                  '0', 'table left unpartitioned');

-- undo: partition_data_proc and undo_partition_proc work on subpartitioned tables
INSERT INTO t.h (id, d) VALUES (1, '2026-11-18 08:00:00'), (2, '2026-11-18 08:00:00'), (3, '2026-11-19 08:00:00'), (9, '2026-12-30 08:00:00');
CALL tap.partition_rows_is('t', 'h', 'pmax', 1, 'a row waits in pmax');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.h'', NULL, NULL)', 'partition_data_proc drains pmax');
CALL tap.partition_rows_is('t', 'h', 'pmax', 0, 'pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''h'' AND PARTITION_NAME = ''p20261230''
                      AND SUBPARTITION_NAME IS NOT NULL', '4', 'the new partition has its subpartitions');
CREATE TABLE t.h_plain (id BIGINT NOT NULL, d DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, d));
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.h'', ''t.h_plain'', ''{"batch_size": 2}'')', 'undo_partition_proc');
CALL tap.query_is('SELECT COUNT(*) FROM t.h_plain', '4', 'all rows moved');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''h'' AND PARTITION_NAME IS NOT NULL',
                  '0', 'partitioning removed');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''h''', '0', 'config row deleted');

CALL tap.finish();
