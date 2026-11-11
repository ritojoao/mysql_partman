-- option list: LIST COLUMNS(id), one partition per id (interval 1), no catch-all partition. Creation, adoption,
-- premake, retention (drop and keep_table), inspection, dry run, manual operations and the refusals.
CALL tap.plan(54);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

-- ---- creation ------------------------------------------------------------------------------------
CREATE TABLE t.l (id BIGINT NOT NULL PRIMARY KEY, v INT);
CALL tap.lives_ok('CALL partman.create_partition(''t.l'', ''id'', ''1'', ''{"premake": 3, "list": true}'')', 'create_partition with option list');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_type, partition_method, has_pmax, partition_interval, premake) FROM partman.part_config WHERE table_name = ''l''',
                  'id|list_columns|0|1|3', 'part_config: list_columns, no pmax');
CALL tap.partitions_are('t', 'l', 'p0,p1,p2,p3', 'one partition per id: the current one and 3 ahead');
CALL tap.query_is('SELECT PARTITION_DESCRIPTION FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''l'' AND PARTITION_NAME = ''p2''', '2', 'VALUES IN (2)');
CALL tap.query_is('SELECT PARTITION_METHOD FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''l'' AND PARTITION_NAME = ''p0''', 'LIST COLUMNS', 'the table is LIST COLUMNS');
INSERT INTO t.l VALUES (1, 1), (3, 1);
CALL tap.partition_rows_is('t', 'l', 'p3', 1, 'the row with id 3 is in p3');
CALL tap.throws_ok('INSERT INTO t.l VALUES (4, 1)', 'no partition for value', 'an id without a partition is refused by MySQL');

-- maintenance appends with ADD PARTITION ... VALUES IN
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance: premake 3 past the highest id');
CALL tap.partitions_are('t', 'l', 'p0,p1,p2,p3,p4,p5,p6', 'p4 to p6 appended');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''l'' AND action = ''premake'' AND status = ''ok'' AND statement LIKE ''ALTER TABLE `t`.`l` ADD PARTITION (PARTITION `p4` VALUES IN (4), PARTITION `p5` VALUES IN (5), PARTITION `p6` VALUES IN (6))''',
                  '1', 'the statement is ADD PARTITION ... VALUES IN');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''l'' AND (statement LIKE ''%REORGANIZE%'' OR action = ''check_pmax'')', '0', 'no REORGANIZE and no check_pmax');
INSERT INTO t.l VALUES (4, 1), (6, 1);
CALL partman.run_maintenance();
CALL tap.has_partition('t', 'l', 'p9', 'premake follows the highest id');
CALL tap.hasnt_partition('t', 'l', 'p10', 'and stops at premake');

-- dry run
INSERT INTO t.l VALUES (9, 1);
CALL partman.run_maintenance_table('t.l', NULL, TRUE);
CALL tap.partition_count_is('t', 'l', 10, 'dry run: layout unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''l'' AND status = ''dry_run'' AND statement LIKE ''%ADD PARTITION (PARTITION `p10` VALUES IN (10), PARTITION `p11` VALUES IN (11), PARTITION `p12` VALUES IN (12))''',
                  '1', 'dry run: statement logged');
CALL partman.run_maintenance_table('t.l', NULL, FALSE);
CALL tap.has_partition('t', 'l', 'p12', 'real run creates them');

-- inspection
CALL partman.show_partitions('t.l', 'ASC');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE is_pmax = 1', '0', 'show_partitions: no pmax row');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.partman_result WHERE partition_name = ''p5''', '5 / 6', 'show_partitions: value and value + 1');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.partman_result WHERE partition_name = ''p0''', '0 / 1', 'show_partitions: first partition');
CALL tap.query_is('SELECT GROUP_CONCAT(partition_name) FROM partman.partman_result WHERE is_current = 1', 'p9', 'show_partitions: current partition holds the highest id');
CALL tap.query_is('SELECT partition_name FROM partman.partman_result ORDER BY position DESC LIMIT 1', 'p12', 'show_partitions: ordered by id');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.`partitions` WHERE table_name = ''l'' AND partition_name = ''p12''', '12 / 13', 'partitions view');
CALL tap.query_is('SELECT CONCAT_WS(''|'', `partitions`, oldest_partition, newest_partition) FROM partman.status WHERE table_name = ''l''', '13|p0|p12', 'status view');
CALL partman.show_partition_name('t.l', '7');
CALL tap.query_is('SELECT partition_name FROM partman.partman_result', 'p7', 'show_partition_name');

-- manual create appends up to the id
CALL partman.create_partition_id('t.l', 15);
CALL tap.has_partition('t', 'l', 'p15', 'create_partition_id appended up to the id');
CALL tap.query_is('SELECT PARTITION_DESCRIPTION FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''l'' AND PARTITION_NAME = ''p15''', '15', 'create_partition_id: VALUES IN (15)');
CALL tap.lives_ok('CALL partman.create_partition_id(''t.l'', 3)', 'create_partition_id on an existing id does nothing');
CALL tap.partition_count_is('t', 'l', 16, 'still 16 partitions');

-- retention by DROP: highest id 9, retention 5 drops the ids below 4; the last partition stays
UPDATE partman.part_config SET retention = '5', retention_keep_table = 0 WHERE table_name = 'l';
CALL partman.run_maintenance();
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''l''',
                  'p4,p5,p6,p7,p8,p9,p10,p11,p12,p13,p14,p15', 'retention dropped ids 0 to 3');
CALL tap.query_is('SELECT COUNT(*) FROM t.l', '3', 'rows of the dropped partitions are gone');

-- retention by exchange
UPDATE partman.part_config SET retention_keep_table = 1, retention_schema = 't_archive' WHERE table_name = 'l';
INSERT INTO t.l VALUES (12, 1);
CALL partman.run_maintenance();
CALL tap.has_table('t_archive', 'l_p4', 'archive table for the expired partition');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.l_p4', '1', 'archive table holds the row');
CALL tap.hasnt_partition('t', 'l', 'p4', 'partition gone from the parent');
CALL tap.hasnt_partition('t', 'l', 'p6', 'every id below the cut is gone');
CALL tap.has_partition('t', 'l', 'p7', 'the cut partition stays');

-- drop_partition_id, gap fill, dump, check_default
CALL partman.drop_partition_id('t.l', 4, 0, NULL, 0);
CALL tap.hasnt_partition('t', 'l', 'p7', 'drop_partition_id: below the cut is gone');
CALL tap.has_partition('t', 'l', 'p8', 'drop_partition_id: the cut stays');
CALL tap.lives_ok('CALL partman.partition_gap_fill(''t.l'', 0)', 'gap fill: nothing to do on a LIST layout');
CALL tap.partition_count_is('t', 'l', 8, 'gap fill left the layout alone');
CALL partman.dump_partitioned_table_definition('t.l');
CALL tap.query_is('SELECT statement LIKE ''PARTITION BY LIST COLUMNS(`id`) (PARTITION `p8` VALUES IN (8), PARTITION `p9` VALUES IN (9), %`p15` VALUES IN (15))'' FROM partman.partman_result WHERE kind = ''partition_by''',
                  '1', 'dump: LIST COLUMNS with VALUES IN');
CALL tap.query_is('SELECT statement LIKE ''%"list": true%'' FROM partman.partman_result WHERE kind = ''create_partition''', '1', 'dump: list option');
CALL partman.check_default(1);
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'check_default: nothing to report on a LIST table');

-- ---- adoption --------------------------------------------------------------------------------------
CREATE TABLE t.la (id BIGINT NOT NULL PRIMARY KEY, v INT)
  PARTITION BY LIST COLUMNS (id) (PARTITION p100 VALUES IN (100), PARTITION p101 VALUES IN (101), PARTITION p102 VALUES IN (102));
INSERT INTO t.la VALUES (101, 1);
CALL tap.lives_ok('CALL partman.create_partition(''t.la'', ''id'', ''1'', ''{"premake": 2, "list": true}'')', 'adopt a LIST COLUMNS table');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_method, has_pmax) FROM partman.part_config WHERE table_name = ''la''', 'list_columns|0', 'adopted: list_columns');
CALL tap.partitions_are('t', 'la', 'p100,p101,p102,p103', 'premake 2 past the highest id');
CALL tap.query_is('SELECT COUNT(*) FROM t.la', '1', 'rows untouched by the adoption');

-- ---- refusals ---------------------------------------------------------------------------------------
CREATE TABLE t.r1 (id BIGINT NOT NULL PRIMARY KEY, v INT);
CALL tap.throws_ok('CALL partman.create_partition(''t.r1'', ''id'', ''10'', ''{"premake": 1, "list": true}'')',
                   '^partman: option list needs an integer control column', 'interval other than 1');
CALL tap.throws_ok('CALL partman.create_partition(''t.r1'', ''id'', ''1'', ''{"premake": 1, "list": true, "pmax": true}'')',
                   '^partman: option pmax cannot be true with option list', 'pmax true with list');
CREATE TABLE t.r2 (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created));
CALL tap.throws_ok('CALL partman.create_partition(''t.r2'', ''created'', ''1 day'', ''{"premake": 1, "list": true}'')',
                   '^partman: option list needs an integer control column', 'time column with list');
CREATE TABLE t.r3 (id BIGINT NOT NULL PRIMARY KEY, v INT)
  PARTITION BY LIST COLUMNS (id) (PARTITION p1 VALUES IN (1), PARTITION p2 VALUES IN (2));
CALL tap.throws_ok('CALL partman.create_partition(''t.r3'', ''id'', ''1'', ''{"premake": 1}'')',
                   '^partman: a LIST COLUMNS\\(id\\) table: use option list', 'a LIST table without option list');
CREATE TABLE t.r4 (id BIGINT NOT NULL PRIMARY KEY, v INT)
  PARTITION BY RANGE COLUMNS (id) (PARTITION p1 VALUES LESS THAN (10), PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.create_partition(''t.r4'', ''id'', ''1'', ''{"premake": 1, "list": true}'')',
                   '^partman: option list needs a table partitioned by LIST COLUMNS\\(id\\), found', 'option list on a RANGE table');
CREATE TABLE t.r5 (id BIGINT NOT NULL PRIMARY KEY, v INT)
  PARTITION BY LIST COLUMNS (id) (PARTITION p1 VALUES IN (1, 2), PARTITION p3 VALUES IN (3));
CALL tap.throws_ok('CALL partman.create_partition(''t.r5'', ''id'', ''1'', ''{"premake": 1, "list": true}'')',
                   '^partman: ', 'a partition with two values is refused');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name IN (''r1'', ''r2'', ''r3'', ''r4'', ''r5'')', '0', 'nothing registered after the refusals');

-- stop managing
CALL partman.config_cleanup('t.l');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''l''', '0', 'config_cleanup');

CALL tap.finish();
