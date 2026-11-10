-- partition_tablespace on new partitions, plain and subpartitioned. partition_data_directory needs
-- innodb_directories and is only checked for its validation here
CALL tap.plan(15);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
SET SESSION information_schema_stats_expiry = 0;

CREATE TABLESPACE mpm_ts ADD DATAFILE 'mpm_ts.ibd';

CREATE TABLE t.ts (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d));
CALL partman.create_partition('t.ts', 'd', '1 day', '{"premake": 1, "partition_tablespace": "mpm_ts"}');
CALL tap.partitions_are('t', 'ts', 'p20261110,p20261111,pmax', 'partitions created with a tablespace');
CALL tap.query_is('SELECT GROUP_CONCAT(TABLESPACE_NAME ORDER BY PARTITION_ORDINAL_POSITION)
                     FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ts''',
                  'mpm_ts,mpm_ts,mpm_ts', 'every partition in the tablespace');
CALL tap.query_is('SELECT partition_tablespace FROM partman.part_config WHERE table_name = ''ts''', 'mpm_ts', 'recorded');
CALL tap.set_now('2026-11-11 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.ts'', NULL, FALSE)', 'maintenance');
CALL tap.query_is('SELECT TABLESPACE_NAME FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ts'' AND PARTITION_NAME = ''p20261112''',
                  'mpm_ts', 'a premade partition is placed too');
CALL tap.query_is('SELECT TABLESPACE_NAME FROM information_schema.PARTITIONS
                    WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ts'' AND PARTITION_NAME = ''pmax''',
                  'mpm_ts', 'pmax is rebuilt in it');

-- with subpartitions
CREATE TABLE t.tss (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d));
CALL partman.create_partition('t.tss', 'd', '1 day',
  '{"premake": 1, "partition_tablespace": "mpm_ts", "sub_partition_method": "hash", "sub_partition_expr": "id", "sub_partitions": 2}');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''tss'' AND TABLESPACE_NAME = ''mpm_ts''',
                  '6', 'every subpartition in the tablespace');
CALL tap.set_now('2026-11-12 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.tss'', NULL, FALSE)', 'maintenance on subpartitions with a tablespace');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''tss'' AND TABLESPACE_NAME = ''mpm_ts''',
                  '8', 'new subpartitions placed');

-- validation
CREATE TABLE t.ts2 (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d));
CALL tap.throws_ok('CALL partman.create_partition(''t.ts2'', ''d'', ''1 day'', ''{"partition_tablespace": ""}'')', '^partman: ', 'empty tablespace name');
CALL tap.throws_ok('CALL partman.create_partition(''t.ts2'', ''d'', ''1 day'', ''{"partition_data_directory": ""}'')', '^partman: ', 'empty data directory');
CALL tap.throws_ok('CALL partman.create_partition(''t.ts2'', ''d'', ''1 day'', ''{"partition_tablespace": "no_such_ts"}'')', '.', 'unknown tablespace is refused by MySQL');
CALL tap.throws_ok('CALL partman.create_partition(''t.ts2'', ''d'', ''1 day'', ''{"partition_tablespace": "mpm_ts", "partition_data_directory": "/tmp/mpm"}'')', '^partman: ', 'data directory with a tablespace is refused');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''ts2''', '0', 'nothing registered');

-- dump carries the tablespace in the options
CALL partman.dump_partitioned_table_definition('t.ts');
CALL tap.query_is('SELECT statement LIKE ''%mpm_ts%'' FROM partman.partman_result WHERE kind = ''create_partition''', '1', 'dump: partition_tablespace in the call');

DROP TABLE t.ts;
DROP TABLE t.tss;
DROP TABLESPACE mpm_ts;
CALL tap.finish();
