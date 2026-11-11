-- partition_data_directory: validation, recording, the generated DDL, and an unusable directory. A live DATA DIRECTORY
-- needs the path in the server's innodb_directories, so this test never relies on one: the placement is checked in
-- the statements maintenance would run (dry run) and in what a refused directory leaves behind.
-- partition_tablespace is gone (MySQL refuses shared tablespaces for partitioned tables): an unknown option now.
CALL tap.plan(21);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

-- recording: adopt a layout that needs no new partition, so no DDL carries the directory yet
CREATE TABLE t.dd (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d))
  PARTITION BY RANGE COLUMNS (d) (
    PARTITION p20261110 VALUES LESS THAN ('2026-11-11 00:00:00'),
    PARTITION p20261111 VALUES LESS THAN ('2026-11-12 00:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.lives_ok('CALL partman.create_partition(''t.dd'', ''d'', ''1 day'', ''{"premake": 1, "partition_data_directory": "/mpm/data"}'')',
                  'adopt with partition_data_directory');
CALL tap.query_is('SELECT partition_data_directory FROM partman.part_config WHERE table_name = ''dd''', '/mpm/data', 'recorded in part_config');
CALL tap.partitions_are('t', 'dd', 'p20261110,p20261111,pmax', 'the adoption created nothing');

CREATE TABLE t.dd2 (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d))
  PARTITION BY RANGE COLUMNS (d) SUBPARTITION BY HASH (id) SUBPARTITIONS 2 (
    PARTITION p20261110 VALUES LESS THAN ('2026-11-11 00:00:00'),
    PARTITION p20261111 VALUES LESS THAN ('2026-11-12 00:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.lives_ok('CALL partman.create_partition(''t.dd2'', ''d'', ''1 day'', ''{"premake": 1, "partition_data_directory": "/mpm/data"}'')',
                  'adopt a subpartitioned table with partition_data_directory');
CALL tap.query_is('SELECT CONCAT_WS('','', sub_partitions, partition_data_directory) FROM partman.part_config WHERE table_name = ''dd2''',
                  '2,/mpm/data', 'recorded with the subpartition count');

-- the dump carries the option in the create_partition call
CALL partman.dump_partitioned_table_definition('t.dd');
CALL tap.query_is('SELECT statement LIKE ''%partition_data_directory%/mpm/data%'' FROM partman.partman_result WHERE kind = ''create_partition''',
                  '1', 'dump: partition_data_directory in the call');

-- validation
CREATE TABLE t.dd3 (id BIGINT NOT NULL, d DATETIME NOT NULL, PRIMARY KEY (id, d));
CALL tap.throws_ok('CALL partman.create_partition(''t.dd3'', ''d'', ''1 day'', ''{"partition_data_directory": ""}'')',
                   '^partman: option partition_data_directory must be ', 'empty data directory');
CALL tap.throws_ok('CALL partman.create_partition(''t.dd3'', ''d'', ''1 day'', ''{"partition_data_directory": 5}'')',
                   '^partman: option partition_data_directory must be ', 'data directory that is not a string');
CALL tap.throws_ok('CALL partman.create_partition(''t.dd3'', ''d'', ''1 day'', ''{"partition_tablespace": "ts1"}'')',
                   '^partman: unknown option partition_tablespace$', 'partition_tablespace is an unknown option');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''dd3''', '0', 'nothing registered by the refusals');

-- a directory MySQL cannot use: clear error, nothing created
CALL tap.throws_ok('CALL partman.create_partition(''t.dd3'', ''d'', ''1 day'', ''{"premake": 1, "partition_data_directory": "/mpm_no_such_directory/data"}'')',
                   '^partman: .', 'an unusable directory is refused');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''dd3''', '0', 'no config left behind');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''dd3'' AND PARTITION_NAME IS NOT NULL',
                  '0', 'the table was not partitioned');

-- the DDL maintenance would run: the directory on every new partition, pmax included, on subpartitions one by one
CALL tap.set_now('2026-11-11 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance_table(NULL, NULL, TRUE)', 'dry run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dd'' AND status = ''dry_run''
                     AND statement LIKE ''%PARTITION `p20261112` VALUES LESS THAN (%) DATA DIRECTORY = ''''/mpm/data''''%''',
                  '1', 'dry run: the new partition carries DATA DIRECTORY');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dd'' AND status = ''dry_run''
                     AND statement LIKE ''%PARTITION pmax VALUES LESS THAN (MAXVALUE) DATA DIRECTORY = ''''/mpm/data''''%''',
                  '1', 'dry run: pmax is rebuilt with it');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''dd2'' AND status = ''dry_run''
                     AND statement LIKE ''%SUBPARTITION `p20261112sp0` DATA DIRECTORY = ''''/mpm/data'''', SUBPARTITION `p20261112sp1` DATA DIRECTORY = ''''/mpm/data''''%''',
                  '1', 'dry run: every subpartition carries it');
CALL tap.partitions_are('t', 'dd', 'p20261110,p20261111,pmax', 'the dry run changed nothing');

-- for real the server refuses the directory: the error is logged and the layout is left as it was
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.dd'', NULL, FALSE)', 'maintenance does not stop on the refusal');
CALL tap.partitions_are('t', 'dd', 'p20261110,p20261111,pmax', 'nothing created in the unusable directory');
CALL tap.log_count_is('t.dd', 'premake', 'error', 1, 'the refusal is logged');

DELETE FROM partman.part_config WHERE table_schema = 't';
DROP TABLE t.dd, t.dd2, t.dd3;
CALL tap.finish();
