-- adopt an existing subpartitioned table: method and count are read from the table
CALL tap.plan(16);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

CREATE TABLE t.a (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d))
  PARTITION BY RANGE COLUMNS (d) SUBPARTITION BY HASH (id) SUBPARTITIONS 3 (
    PARTITION p20261110 VALUES LESS THAN ('2026-11-11 00:00:00'),
    PARTITION p20261111 VALUES LESS THAN ('2026-11-12 00:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
INSERT INTO t.a (id, d) VALUES (1, '2026-11-10 08:00:00'), (2, '2026-11-11 08:00:00');

CALL tap.lives_ok('CALL partman.create_parent(''t.a'', ''d'', ''time'', ''1 day'', 2)', 'adopt');
CALL tap.query_is('SELECT CONCAT_WS('','', sub_partition_method, sub_partitions, retention_keep_table) FROM partman.part_config WHERE table_name = ''a''',
                  'hash,3,0', 'method and count recorded, keep_table 0');
CALL tap.partitions_are('t', 'a', 'p20261110,p20261111,p20261112,pmax', 'premade by the adoption: premake 2 ahead of today');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''a''',
                  '12', 'new partitions follow the subpartition count');
CALL tap.query_is('SELECT COUNT(*) FROM t.a', '2', 'rows untouched');

CALL tap.set_now('2026-11-13 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.a'', NULL, FALSE)', 'maintenance');
CALL tap.has_partition('t', 'a', 'p20261115', 'premake keeps going');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''a'' AND status = ''error''', '0', 'no errors logged');

-- refusals
CREATE TABLE t.a2 (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d))
  PARTITION BY RANGE COLUMNS (d) SUBPARTITION BY HASH (id) SUBPARTITIONS 2 (
    PARTITION p20261110 VALUES LESS THAN ('2026-11-11 00:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.create_partition(''t.a2'', ''d'', ''1 day'', ''{"sub_partition_method": "hash", "sub_partition_expr": "id", "sub_partitions": 2}'')',
                   '^partman: ', 'subpartition options on an already partitioned table');
CALL tap.throws_ok('CALL partman.create_partition(''t.a2'', ''d'', ''1 day'', ''{"retention_keep_table": true}'')',
                   '^partman: retention_keep_table needs EXCHANGE', 'keep_table true on an adopted subpartitioned table');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''a2''', '0', 'nothing registered');

CREATE TABLE t.a3 (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d))
  PARTITION BY RANGE COLUMNS (d) SUBPARTITION BY LINEAR HASH (id) SUBPARTITIONS 2 (
    PARTITION p20261110 VALUES LESS THAN ('2026-11-11 00:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.create_parent(''t.a3'', ''d'', ''time'', ''1 day'', 2)', '^partman: ', 'LINEAR subpartitioning is refused');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''a3''', '0', 'LINEAR table not registered');

-- KEY subpartitioning is adopted too (information_schema may show the expression text empty or formatted differently)
CREATE TABLE t.a4 (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d))
  PARTITION BY RANGE COLUMNS (d) SUBPARTITION BY KEY (id) SUBPARTITIONS 2 (
    PARTITION p20261110 VALUES LESS THAN ('2026-11-11 00:00:00'),
    PARTITION p20261111 VALUES LESS THAN ('2026-11-12 00:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.lives_ok('CALL partman.create_parent(''t.a4'', ''d'', ''time'', ''1 day'', 1)', 'adopt a KEY subpartitioned table');
CALL tap.query_is('SELECT CONCAT_WS('','', sub_partition_method, sub_partitions) FROM partman.part_config WHERE table_name = ''a4''',
                  'key,2', 'KEY method and count recorded');
CALL partman.dump_partitioned_table_definition('t.a4');
CALL tap.query_is('SELECT statement LIKE ''%SUBPARTITION BY KEY(%) SUBPARTITIONS 2 (%'' FROM partman.partman_result WHERE kind = ''partition_by''',
                  '1', 'dump of an adopted KEY table is not NULL');

CALL tap.finish();
