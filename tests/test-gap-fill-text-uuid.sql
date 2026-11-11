-- partition_gap_fill on tables whose control column holds the time as text (option text_format) or in a UUIDv7
-- (BINARY(16) and CHAR(36)): a partition that spans four days is split into daily pieces, with bounds written in
-- the format of the column. Dry run, real run, names, bounds, rows and a second run that changes nothing.
CALL tap.plan(69);
SET SESSION time_zone = '+00:00';
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');
DROP DATABASE IF EXISTS tgf;
CREATE DATABASE tgf;

-- text_format datetime: pold [NULL, 11-01)  pwide [11-01, 11-05) = four days  then the grid
CREATE TABLE tgf.gt (id BIGINT NOT NULL AUTO_INCREMENT, ts VARCHAR(19) NOT NULL, PRIMARY KEY (id, ts))
  PARTITION BY RANGE COLUMNS(ts) (
    PARTITION pold VALUES LESS THAN ('2026-11-01 00:00:00'),
    PARTITION pwide VALUES LESS THAN ('2026-11-05 00:00:00'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.lives_ok('CALL partman.create_partition(''tgf.gt'', ''ts'', ''1 day'', ''{"premake": 1, "text_format": "datetime"}'')', 'text: create_partition adopts the layout');
INSERT INTO tgf.gt (ts) VALUES ('2026-10-20 00:00:00');
INSERT INTO tgf.gt (ts) VALUES ('2026-11-02 00:00:00');
INSERT INTO tgf.gt (ts) VALUES ('2026-11-04 23:00:00');
CALL tap.partitions_are('tgf', 'gt', 'pold,pwide,p20261105,p20261106,p20261107,p20261108,p20261109,p20261110,p20261111,pmax', 'text: a wide partition, then the grid');

CALL tap.lives_ok('CALL partman.partition_gap_fill(''tgf.gt'', 1)', 'text: dry run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '1', 'text: one statement planned');
CALL tap.query_is('SELECT statement FROM partman.partman_result',
                  'ALTER TABLE `tgf`.`gt` REORGANIZE PARTITION `pwide` INTO (PARTITION `p20261101` VALUES LESS THAN (''2026-11-02 00:00:00''), PARTITION `p20261102` VALUES LESS THAN (''2026-11-03 00:00:00''), PARTITION `p20261103` VALUES LESS THAN (''2026-11-04 00:00:00''), PARTITION `p20261104` VALUES LESS THAN (''2026-11-05 00:00:00''))',
                  'text: the statement, pieces one interval wide');
CALL tap.partition_count_is('tgf', 'gt', 10, 'text: dry run changed nothing');
CALL tap.log_count_is('tgf.gt', 'gap_fill', 'dry_run', 1, 'text: dry run logged');

CALL tap.lives_ok('CALL partman.partition_gap_fill(''tgf.gt'', 0)', 'text: split');
CALL tap.partitions_are('tgf', 'gt', 'pold,p20261101,p20261102,p20261103,p20261104,p20261105,p20261106,p20261107,p20261108,p20261109,p20261110,p20261111,pmax', 'text: pwide replaced by four daily partitions, pold kept');
CALL tap.partition_bound_is('tgf', 'gt', 'p20261103', '''2026-11-04 00:00:00''', 'text: bound of a piece');
CALL tap.partition_bound_is('tgf', 'gt', 'p20261104', '''2026-11-05 00:00:00''', 'text: last piece ends at the old bound');
CALL tap.lives_ok('CALL partman.show_partitions(''tgf.gt'', ''ASC'')', 'text: show_partitions');
CALL tap.query_is('SELECT GROUP_CONCAT(CONCAT(lower_bound, '' / '', upper_bound) ORDER BY partition_name SEPARATOR '' | '') FROM partman.partman_result WHERE partition_name IN (''p20261101'', ''p20261102'', ''p20261103'', ''p20261104'')',
                  '2026-11-01 00:00:00 / 2026-11-02 00:00:00 | 2026-11-02 00:00:00 / 2026-11-03 00:00:00 | 2026-11-03 00:00:00 / 2026-11-04 00:00:00 | 2026-11-04 00:00:00 / 2026-11-05 00:00:00', 'text: the pieces are contiguous');
CALL tap.partition_rows_is('tgf', 'gt', 'p20261101', 0, 'text: empty piece');
CALL tap.partition_rows_is('tgf', 'gt', 'p20261102', 1, 'text: row on a lower bound goes to the partition that starts there');
CALL tap.partition_rows_is('tgf', 'gt', 'p20261104', 1, 'text: row of the last day');
CALL tap.partition_rows_is('tgf', 'gt', 'pold', 1, 'text: row of pold kept');
CALL tap.log_count_is('tgf.gt', 'gap_fill', 'ok', 1, 'text: logged');

CALL tap.lives_ok('CALL partman.partition_gap_fill(''tgf.gt'', 0)', 'text: second run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'text: second run, nothing to split');
CALL tap.partition_count_is('tgf', 'gt', 13, 'text: layout unchanged');
CALL tap.log_count_is('tgf.gt', 'gap_fill', 'ok', 1, 'text: nothing more logged');
INSERT INTO tgf.gt (ts) VALUES ('2026-11-03 10:00:00');
CALL tap.partition_rows_is('tgf', 'gt', 'p20261103', 1, 'text: a row of the middle day lands in its new partition');

-- UUIDv7 is refused on MariaDB (create_partition: uuid7 control columns are not supported on this server version)
CALL tap.skip_mariadb(46, 'uuid7 control columns are not supported on this server version');
-- uuid v7 on BINARY(16): the same layout, bounds are the smallest UUID of the instant (UTC)
CREATE TABLE tgf.gu (id BINARY(16) NOT NULL, v INT, PRIMARY KEY (id))
  PARTITION BY RANGE COLUMNS(id) (
    PARTITION pold VALUES LESS THAN (_binary 0x01A19467E80000000000000000000000),
    PARTITION pwide VALUES LESS THAN (_binary 0x01A1A901580000000000000000000000),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.lives_ok('CALL partman.create_partition(''tgf.gu'', ''id'', ''1 day'', ''{"premake": 1, "uuid": "v7"}'')', 'uuid binary: create_partition adopts the layout');
INSERT INTO tgf.gu VALUES (UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-10-20 00:00:00') * 1000), 12, '0'), '70008000000000000001')), 1);
INSERT INTO tgf.gu VALUES (UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-02 00:00:00') * 1000), 12, '0'), '70008000000000000002')), 2);
INSERT INTO tgf.gu VALUES (UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-04 23:00:00') * 1000), 12, '0'), '70008000000000000003')), 3);
CALL tap.partitions_are('tgf', 'gu', 'pold,pwide,p20261105,p20261106,p20261107,p20261108,p20261109,p20261110,p20261111,pmax', 'uuid binary: a wide partition, then the grid');

CALL tap.lives_ok('CALL partman.partition_gap_fill(''tgf.gu'', 1)', 'uuid binary: dry run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '1', 'uuid binary: one statement planned');
CALL tap.query_is('SELECT statement FROM partman.partman_result',
                  'ALTER TABLE `tgf`.`gu` REORGANIZE PARTITION `pwide` INTO (PARTITION `p20261101` VALUES LESS THAN (X''01A1998E440000000000000000000000''), PARTITION `p20261102` VALUES LESS THAN (X''01A19EB4A00000000000000000000000''), PARTITION `p20261103` VALUES LESS THAN (X''01A1A3DAFC0000000000000000000000''), PARTITION `p20261104` VALUES LESS THAN (X''01A1A901580000000000000000000000''))',
                  'uuid binary: the statement, pieces one interval wide');
CALL tap.partition_count_is('tgf', 'gu', 10, 'uuid binary: dry run changed nothing');
CALL tap.log_count_is('tgf.gu', 'gap_fill', 'dry_run', 1, 'uuid binary: dry run logged');

CALL tap.lives_ok('CALL partman.partition_gap_fill(''tgf.gu'', 0)', 'uuid binary: split');
CALL tap.partitions_are('tgf', 'gu', 'pold,p20261101,p20261102,p20261103,p20261104,p20261105,p20261106,p20261107,p20261108,p20261109,p20261110,p20261111,pmax', 'uuid binary: pwide replaced by four daily partitions, pold kept');
-- information_schema renders a BINARY literal as _binary 0x... or 0x... depending on the server version
CALL tap.query_is('SELECT UPPER(REGEXP_REPLACE(PARTITION_DESCRIPTION, ''^(_binary )?(0[xX]|[xX]'''')|''''$'', '''')) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''tgf'' AND TABLE_NAME = ''gu'' AND PARTITION_NAME = ''p20261103''',
                  '01A1A3DAFC0000000000000000000000', 'uuid binary: bound of a piece');
CALL tap.query_is('SELECT UPPER(REGEXP_REPLACE(PARTITION_DESCRIPTION, ''^(_binary )?(0[xX]|[xX]'''')|''''$'', '''')) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''tgf'' AND TABLE_NAME = ''gu'' AND PARTITION_NAME = ''p20261104''',
                  '01A1A901580000000000000000000000', 'uuid binary: last piece ends at the old bound');
CALL tap.lives_ok('CALL partman.show_partitions(''tgf.gu'', ''ASC'')', 'uuid binary: show_partitions');
CALL tap.query_is('SELECT GROUP_CONCAT(CONCAT(lower_bound, '' / '', upper_bound) ORDER BY partition_name SEPARATOR '' | '') FROM partman.partman_result WHERE partition_name IN (''p20261101'', ''p20261102'', ''p20261103'', ''p20261104'')',
                  '2026-11-01 00:00:00 / 2026-11-02 00:00:00 | 2026-11-02 00:00:00 / 2026-11-03 00:00:00 | 2026-11-03 00:00:00 / 2026-11-04 00:00:00 | 2026-11-04 00:00:00 / 2026-11-05 00:00:00', 'uuid binary: the pieces are contiguous');
CALL tap.partition_rows_is('tgf', 'gu', 'p20261101', 0, 'uuid binary: empty piece');
CALL tap.partition_rows_is('tgf', 'gu', 'p20261102', 1, 'uuid binary: row on a lower bound goes to the partition that starts there');
CALL tap.partition_rows_is('tgf', 'gu', 'p20261104', 1, 'uuid binary: row of the last day');
CALL tap.partition_rows_is('tgf', 'gu', 'pold', 1, 'uuid binary: row of pold kept');
CALL tap.log_count_is('tgf.gu', 'gap_fill', 'ok', 1, 'uuid binary: logged');

CALL tap.lives_ok('CALL partman.partition_gap_fill(''tgf.gu'', 0)', 'uuid binary: second run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'uuid binary: second run, nothing to split');
CALL tap.partition_count_is('tgf', 'gu', 13, 'uuid binary: layout unchanged');
CALL tap.log_count_is('tgf.gu', 'gap_fill', 'ok', 1, 'uuid binary: nothing more logged');
INSERT INTO tgf.gu VALUES (UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-03 10:00:00') * 1000), 12, '0'), '70008000000000000004')), 4);
CALL tap.partition_rows_is('tgf', 'gu', 'p20261103', 1, 'uuid binary: a row of the middle day lands in its new partition');

-- uuid v7 on CHAR(36): the same layout, bounds are the lowercase text of the smallest UUID
CREATE TABLE tgf.gc (id CHAR(36) CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci NOT NULL, v INT, PRIMARY KEY (id))
  PARTITION BY RANGE COLUMNS(id) (
    PARTITION pold VALUES LESS THAN ('01a19467-e800-0000-0000-000000000000'),
    PARTITION pwide VALUES LESS THAN ('01a1a901-5800-0000-0000-000000000000'),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.lives_ok('CALL partman.create_partition(''tgf.gc'', ''id'', ''1 day'', ''{"premake": 1, "uuid": "v7"}'')', 'uuid char: create_partition adopts the layout');
SET @x = LPAD(LOWER(HEX(UNIX_TIMESTAMP('2026-10-20 00:00:00') * 1000)), 12, '0');
INSERT INTO tgf.gc VALUES (CONCAT(SUBSTRING(@x, 1, 8), '-', SUBSTRING(@x, 9, 4), '-7000-8000-000000000001'), 1);
SET @x = LPAD(LOWER(HEX(UNIX_TIMESTAMP('2026-11-02 00:00:00') * 1000)), 12, '0');
INSERT INTO tgf.gc VALUES (CONCAT(SUBSTRING(@x, 1, 8), '-', SUBSTRING(@x, 9, 4), '-7000-8000-000000000002'), 2);
SET @x = LPAD(LOWER(HEX(UNIX_TIMESTAMP('2026-11-04 23:00:00') * 1000)), 12, '0');
INSERT INTO tgf.gc VALUES (CONCAT(SUBSTRING(@x, 1, 8), '-', SUBSTRING(@x, 9, 4), '-7000-8000-000000000003'), 3);
CALL tap.partitions_are('tgf', 'gc', 'pold,pwide,p20261105,p20261106,p20261107,p20261108,p20261109,p20261110,p20261111,pmax', 'uuid char: a wide partition, then the grid');

CALL tap.lives_ok('CALL partman.partition_gap_fill(''tgf.gc'', 1)', 'uuid char: dry run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '1', 'uuid char: one statement planned');
CALL tap.query_is('SELECT statement FROM partman.partman_result',
                  'ALTER TABLE `tgf`.`gc` REORGANIZE PARTITION `pwide` INTO (PARTITION `p20261101` VALUES LESS THAN (''01a1998e-4400-0000-0000-000000000000''), PARTITION `p20261102` VALUES LESS THAN (''01a19eb4-a000-0000-0000-000000000000''), PARTITION `p20261103` VALUES LESS THAN (''01a1a3da-fc00-0000-0000-000000000000''), PARTITION `p20261104` VALUES LESS THAN (''01a1a901-5800-0000-0000-000000000000''))',
                  'uuid char: the statement, pieces one interval wide');
CALL tap.partition_count_is('tgf', 'gc', 10, 'uuid char: dry run changed nothing');
CALL tap.log_count_is('tgf.gc', 'gap_fill', 'dry_run', 1, 'uuid char: dry run logged');

CALL tap.lives_ok('CALL partman.partition_gap_fill(''tgf.gc'', 0)', 'uuid char: split');
CALL tap.partitions_are('tgf', 'gc', 'pold,p20261101,p20261102,p20261103,p20261104,p20261105,p20261106,p20261107,p20261108,p20261109,p20261110,p20261111,pmax', 'uuid char: pwide replaced by four daily partitions, pold kept');
CALL tap.partition_bound_is('tgf', 'gc', 'p20261103', '''01a1a3da-fc00-0000-0000-000000000000''', 'uuid char: bound of a piece');
CALL tap.partition_bound_is('tgf', 'gc', 'p20261104', '''01a1a901-5800-0000-0000-000000000000''', 'uuid char: last piece ends at the old bound');
CALL tap.lives_ok('CALL partman.show_partitions(''tgf.gc'', ''ASC'')', 'uuid char: show_partitions');
CALL tap.query_is('SELECT GROUP_CONCAT(CONCAT(lower_bound, '' / '', upper_bound) ORDER BY partition_name SEPARATOR '' | '') FROM partman.partman_result WHERE partition_name IN (''p20261101'', ''p20261102'', ''p20261103'', ''p20261104'')',
                  '2026-11-01 00:00:00 / 2026-11-02 00:00:00 | 2026-11-02 00:00:00 / 2026-11-03 00:00:00 | 2026-11-03 00:00:00 / 2026-11-04 00:00:00 | 2026-11-04 00:00:00 / 2026-11-05 00:00:00', 'uuid char: the pieces are contiguous');
CALL tap.partition_rows_is('tgf', 'gc', 'p20261101', 0, 'uuid char: empty piece');
CALL tap.partition_rows_is('tgf', 'gc', 'p20261102', 1, 'uuid char: row on a lower bound goes to the partition that starts there');
CALL tap.partition_rows_is('tgf', 'gc', 'p20261104', 1, 'uuid char: row of the last day');
CALL tap.partition_rows_is('tgf', 'gc', 'pold', 1, 'uuid char: row of pold kept');
CALL tap.log_count_is('tgf.gc', 'gap_fill', 'ok', 1, 'uuid char: logged');

CALL tap.lives_ok('CALL partman.partition_gap_fill(''tgf.gc'', 0)', 'uuid char: second run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'uuid char: second run, nothing to split');
CALL tap.partition_count_is('tgf', 'gc', 13, 'uuid char: layout unchanged');
CALL tap.log_count_is('tgf.gc', 'gap_fill', 'ok', 1, 'uuid char: nothing more logged');
SET @x = LPAD(LOWER(HEX(UNIX_TIMESTAMP('2026-11-03 10:00:00') * 1000)), 12, '0');
INSERT INTO tgf.gc VALUES (CONCAT(SUBSTRING(@x, 1, 8), '-', SUBSTRING(@x, 9, 4), '-7000-8000-000000000004'), 4);
CALL tap.partition_rows_is('tgf', 'gc', 'p20261103', 1, 'uuid char: a row of the middle day lands in its new partition');

-- cleanup
DELETE FROM partman.part_config WHERE table_schema = 'tgf';
DROP DATABASE tgf;
SET SESSION time_zone = SYSTEM;

CALL tap.finish();
