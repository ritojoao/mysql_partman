-- experimental: option uuid "v7" on a BINARY(16) column holding UUIDv7. The first 48 bits are the Unix time in
-- milliseconds, so RANGE COLUMNS bounds are the smallest UUID of the boundary instant (UTC). Creation, premake,
-- retention, inspection, dry run, manual operations, gap fill, dump and the refusals.
CALL tap.plan(47);
SET SESSION time_zone = '+00:00';
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

-- a UUIDv7-shaped value for a UTC instant (milliseconds), with version 7 and the variant bits set
SET @ms = UNIX_TIMESTAMP('2026-11-10 12:00:00') * 1000;

CREATE TABLE t.u (id BINARY(16) NOT NULL, v INT, PRIMARY KEY (id));
CALL tap.lives_ok('CALL partman.create_partition(''t.u'', ''id'', ''1 day'', ''{"premake": 2, "uuid": "v7"}'')', 'create_partition with option uuid');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_type, partition_method, control_type, has_pmax, partition_interval) FROM partman.part_config WHERE table_name = ''u''',
                  'time|range_columns_uuid7|binary|1|1 day', 'part_config: range_columns_uuid7');
CALL tap.partitions_are('t', 'u', 'p20261110,p20261111,p20261112,pmax', 'the current day and 2 ahead, then pmax');
-- information_schema renders a BINARY literal as _binary 0x... or 0x... depending on the server version
CALL tap.query_is('SELECT UPPER(REGEXP_REPLACE(PARTITION_DESCRIPTION, ''^(_binary )?(0[xX]|[xX]'''')|''''$'', '''')) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''u'' AND PARTITION_NAME = ''p20261110''',
                  CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-11 00:00:00') * 1000), 12, '0'), '00000000000000000000'), 'bound of p20261110: the smallest UUID of 2026-11-11 00:00:00 UTC');
CALL tap.query_is('SELECT UPPER(REGEXP_REPLACE(PARTITION_DESCRIPTION, ''^(_binary )?(0[xX]|[xX]'''')|''''$'', '''')) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''u'' AND PARTITION_NAME = ''p20261112''',
                  CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-13 00:00:00') * 1000), 12, '0'), '00000000000000000000'), 'bound of the last premade partition');

-- values land by their embedded time
INSERT INTO t.u VALUES (UNHEX(CONCAT(LPAD(HEX(@ms), 12, '0'), '70008000000000000001')), 1);
INSERT INTO t.u VALUES (UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-11 00:00:00') * 1000 - 1), 12, '0'), '7FFF8FFFFFFFFFFFFFFF')), 2);
INSERT INTO t.u VALUES (UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-11 00:00:00') * 1000), 12, '0'), '70008000000000000002')), 3);
INSERT INTO t.u VALUES (UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-12 23:59:59') * 1000), 12, '0'), '70008000000000000003')), 4);
CALL tap.partition_rows_is('t', 'u', 'p20261110', 2, 'the last millisecond of the day stays in the day');
CALL tap.partition_rows_is('t', 'u', 'p20261111', 1, 'the first millisecond goes to the next day');
CALL tap.partition_rows_is('t', 'u', 'p20261112', 1, 'last second of the last day');

-- maintenance advances the layout
CALL tap.set_now('2026-11-12 09:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance two days later');
CALL tap.partitions_are('t', 'u', 'p20261110,p20261111,p20261112,p20261113,p20261114,pmax', 'premake keeps 2 ahead');
CALL tap.query_is('SELECT UPPER(REGEXP_REPLACE(PARTITION_DESCRIPTION, ''^(_binary )?(0[xX]|[xX]'''')|''''$'', '''')) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''u'' AND PARTITION_NAME = ''p20261114''',
                  CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-15 00:00:00') * 1000), 12, '0'), '00000000000000000000'), 'new bound is exact');

-- dry run
CALL tap.set_now('2026-11-14 09:00:00');
CALL partman.run_maintenance_table('t.u', NULL, TRUE);
CALL tap.partition_count_is('t', 'u', 6, 'dry run: layout unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''u'' AND status = ''dry_run'' AND statement LIKE ''%PARTITION `p20261116` VALUES LESS THAN (X''''01A1%''',
                  '1', 'dry run: statement with the binary bound logged');
CALL partman.run_maintenance_table('t.u', NULL, FALSE);
CALL tap.has_partition('t', 'u', 'p20261116', 'real run creates it');

-- inspection: the bounds come back as UTC date-times
CALL partman.show_partitions('t.u', 'ASC');
CALL tap.query_is('SELECT CONCAT(lower_bound IS NULL, ''/'', upper_bound) FROM partman.partman_result WHERE partition_name = ''p20261110''',
                  '1/2026-11-11 00:00:00', 'show_partitions: first partition');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.partman_result WHERE partition_name = ''p20261113''',
                  '2026-11-13 00:00:00 / 2026-11-14 00:00:00', 'show_partitions: bounds converted');
CALL tap.query_is('SELECT GROUP_CONCAT(partition_name) FROM partman.partman_result WHERE is_current = 1', 'p20261114', 'show_partitions: current partition');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.`partitions` WHERE table_name = ''u'' AND partition_name = ''p20261113''',
                  '2026-11-13 00:00:00 / 2026-11-14 00:00:00', 'partitions view');
CALL partman.show_partition_name('t.u', '2026-11-13 12:00:00');
CALL tap.query_is('SELECT partition_name FROM partman.partman_result', 'p20261113', 'show_partition_name');
CALL tap.query_is('SELECT CONCAT(`partitions`, ''/'', premade) FROM partman.status WHERE table_name = ''u''', '8/2', 'status view');

-- retention by DROP: cut = 2026-11-16 12:00 - 3 day = 11-13 12:00
UPDATE partman.part_config SET retention = '3 day', retention_keep_table = 0 WHERE table_name = 'u';
CALL tap.set_now('2026-11-16 12:00:00');
CALL partman.run_maintenance();
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''u''',
                  'p20261113,p20261114,p20261115,p20261116,p20261117,p20261118,pmax', 'retention dropped the days that ended by 11-13 12:00');
CALL tap.query_is('SELECT COUNT(*) FROM t.u', '0', 'rows of the dropped partitions are gone');

-- retention by exchange
INSERT INTO t.u VALUES (UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-13 08:00:00') * 1000), 12, '0'), '70008000000000000004')), 5);
UPDATE partman.part_config SET retention_keep_table = 1, retention_schema = 't_archive' WHERE table_name = 'u';
CALL tap.set_now('2026-11-17 12:00:00');
CALL partman.run_maintenance();
CALL tap.has_table('t_archive', 'u_p20261113', 'archive table for the expired partition');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.u_p20261113', '1', 'archive table holds the row');
CALL tap.hasnt_partition('t', 'u', 'p20261113', 'partition gone from the parent');

-- pmax repair
INSERT INTO t.u VALUES (UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2026-11-27 10:00:00') * 1000), 12, '0'), '70008000000000000005')), 6);
CALL tap.partition_rows_is('t', 'u', 'pmax', 1, 'row landed in pmax');
CALL partman.run_maintenance();
CALL tap.log_count_is('t.u', 'check_pmax', 'alert', 1, 'pmax alert logged');
CALL tap.partition_rows_is('t', 'u', 'p20261127', 1, 'pmax repaired');
CALL tap.partition_rows_is('t', 'u', 'pmax', 0, 'pmax empty again');

-- manual create, drop and gap fill
CALL partman.create_partition_time('t.u', '2026-11-30 00:00:00');
CALL tap.has_partition('t', 'u', 'p20261130', 'create_partition_time: up to the day');
CALL partman.drop_partition_time('t.u', '2 day', 0, NULL, 0);
CALL tap.hasnt_partition('t', 'u', 'p20261114', 'drop_partition_time: expired partition gone');
ALTER TABLE t.u REORGANIZE PARTITION p20261119, p20261120 INTO
  (PARTITION pwide VALUES LESS THAN (_binary 0x01A1FB67180000000000000000000000));
CALL tap.lives_ok('CALL partman.partition_gap_fill(''t.u'', 0)', 'gap fill on a UUIDv7 layout');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''u'' AND PARTITION_NAME IN (''pwide'')', '0', 'gap fill: the wide partition is gone');

-- dump
CALL partman.dump_partitioned_table_definition('t.u');
CALL tap.query_is('SELECT statement LIKE ''PARTITION BY RANGE COLUMNS(`id`) (PARTITION `p2026%VALUES LESS THAN (%01A1%'' FROM partman.partman_result WHERE kind = ''partition_by''',
                  '1', 'dump: RANGE COLUMNS with hex bounds');
CALL tap.query_is('SELECT statement LIKE ''%"uuid": "v7"%'' FROM partman.partman_result WHERE kind = ''create_partition''', '1', 'dump: uuid option');

-- check_default sees the pmax rows
INSERT INTO t.u VALUES (UNHEX(CONCAT(LPAD(HEX(UNIX_TIMESTAMP('2030-01-01 00:00:00') * 1000), 12, '0'), '70008000000000000006')), 7);
CALL partman.check_default(1);
CALL tap.query_is('SELECT GROUP_CONCAT(table_name) FROM partman.partman_result', 'u', 'check_default lists the table with pmax rows');

-- uuid with pmax false
CREATE TABLE t.un (id BINARY(16) NOT NULL, v INT, PRIMARY KEY (id));
CALL tap.lives_ok('CALL partman.create_partition(''t.un'', ''id'', ''1 day'', ''{"premake": 1, "uuid": "v7", "pmax": false}'')', 'uuid with pmax false');
CALL tap.partitions_are('t', 'un', 'p20261117,p20261118', 'uuid without pmax');

-- adoption of a UUIDv7 layout
CREATE TABLE t.ua (id BINARY(16) NOT NULL, v INT, PRIMARY KEY (id))
  PARTITION BY RANGE COLUMNS (id) (
    PARTITION p20261116 VALUES LESS THAN (_binary 0x01A1F4E5C00000000000000000000000),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.lives_ok('CALL partman.create_partition(''t.ua'', ''id'', ''1 day'', ''{"premake": 1, "uuid": "v7"}'')', 'adopt a UUIDv7 layout');
CALL tap.query_is('SELECT partition_method FROM partman.part_config WHERE table_name = ''ua''', 'range_columns_uuid7', 'adopted: range_columns_uuid7');

-- refusals
CREATE TABLE t.r1 (id BINARY(32) NOT NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.create_partition(''t.r1'', ''id'', ''1 day'', ''{"premake": 1, "uuid": "v7"}'')',
                   '^partman: option uuid needs a BINARY\\(16\\) column', 'column that is not BINARY(16)');
CREATE TABLE t.r2 (id BINARY(16) NOT NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.create_partition(''t.r2'', ''id'', ''1 day'', ''{"premake": 1, "uuid": "v4"}'')',
                   '^partman: option uuid must be "v7"', 'only v7');
CALL tap.throws_ok('CALL partman.create_partition(''t.r2'', ''id'', ''1 day'', ''{"premake": 1, "uuid": "v7", "epoch": "milliseconds"}'')',
                   '^partman: option epoch needs an integer column', 'uuid with epoch');
CALL tap.throws_ok('CALL partman.create_partition(''t.r2'', ''id'', ''1 day'', ''{"premake": 1}'')',
                   '^partman: column type binary is not supported', 'a BINARY(16) column without option uuid');
CALL tap.throws_ok('CALL partman.create_partition(''t.r2'', ''id'', ''1 day'', ''{"premake": 1, "uuid": "v7", "list": true}'')',
                   '^partman: option list needs an integer control column', 'uuid with list');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name IN (''r1'', ''r2'')', '0', 'nothing registered after the refusals');

-- stop managing
CALL partman.config_cleanup('t.u');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''u''', '0', 'config_cleanup');

SET SESSION time_zone = SYSTEM;
CALL tap.finish();
