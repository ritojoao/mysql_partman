-- adopting integer-epoch tables already partitioned by RANGE COLUMNS(col) with integer bounds (option epoch):
-- part_config, premake in UTC, retention, inspection, dry run, manual operations and the rejections.
-- The session runs at -03:00 and +09:00: the layout follows UTC.
CALL tap.plan(42);
SET SESSION time_zone = '-03:00';
-- 2026-11-10 12:00:00 UTC
CALL tap.set_now('2026-11-10 09:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

-- ---- milliseconds on a BIGINT --------------------------------------------------------------------
CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL, payload VARCHAR(32), PRIMARY KEY (id, ts))
  PARTITION BY RANGE COLUMNS (ts) (
    PARTITION p20261109 VALUES LESS THAN (1794268800000),
    PARTITION p20261110 VALUES LESS THAN (1794355200000),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
INSERT INTO t.ev (ts) VALUES (1794297600000), (1794355200000), (1794441599999), (1794527999999);

CALL tap.lives_ok('CALL partman.create_partition(''t.ev'', ''ts'', ''1 day'', ''{"epoch": "milliseconds", "premake": 2}'')', 'adopt an epoch layout');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_type, partition_method, epoch, has_pmax, control_type, partition_interval) FROM partman.part_config WHERE table_name = ''ev''',
                  'time|range_int_epoch|milliseconds|1|bigint|1 day', 'part_config: method range_int_epoch, unit milliseconds');
CALL tap.partitions_are('t', 'ev', 'p20261109,p20261110,p20261111,p20261112,pmax', 'premake 2 ahead of today (UTC date)');
CALL tap.partition_bound_is('t', 'ev', 'p20261110', '1794355200000', 'existing bound untouched');
CALL tap.partition_bound_is('t', 'ev', 'p20261111', '1794441600000', 'new bound: 2026-11-12 00:00 UTC in ms');
CALL tap.partition_bound_is('t', 'ev', 'p20261112', '1794528000000', 'last bound');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '4', 'rows untouched by the adoption');
CALL tap.partition_rows_is('t', 'ev', 'p20261111', 2, 'the row on the bound and the last millisecond of the day');

-- maintenance from -03:00 (12:00 UTC on 11-12) and from +09:00 (00:00 UTC on 11-13)
CALL tap.set_now('2026-11-12 09:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance two days later');
CALL tap.partitions_are('t', 'ev', 'p20261109,p20261110,p20261111,p20261112,p20261113,p20261114,pmax', 'premake keeps 2 ahead');
CALL tap.partition_bound_is('t', 'ev', 'p20261114', '1794700800000', 'new bound is exact');
SET SESSION time_zone = '+09:00';
CALL tap.set_now('2026-11-13 09:00:00');
CALL partman.run_maintenance();
CALL tap.partition_bound_is('t', 'ev', 'p20261115', '1794787200000', 'a +09:00 session gives the same boundaries');
SET SESSION time_zone = '-03:00';

-- dry run
CALL tap.set_now('2026-11-14 09:00:00');
CALL partman.run_maintenance_table('t.ev', NULL, TRUE);
CALL tap.partition_count_is('t', 'ev', 8, 'dry run: layout unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ev'' AND status = ''dry_run'' AND statement LIKE ''%PARTITION `p20261116` VALUES LESS THAN (1794873600000)%''',
                  '1', 'dry run: statement with the ms bound logged');
CALL partman.run_maintenance_table('t.ev', NULL, FALSE);
CALL tap.has_partition('t', 'ev', 'p20261116', 'real run creates it');

-- inspection: date-times in UTC
CALL partman.show_partitions('t.ev', 'ASC');
CALL tap.query_is('SELECT CONCAT(lower_bound IS NULL, ''/'', upper_bound) FROM partman.partman_result WHERE partition_name = ''p20261109''',
                  '1/2026-11-10 00:00:00', 'show_partitions: first partition');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.`partitions` WHERE table_name = ''ev'' AND partition_name = ''p20261112''',
                  '2026-11-12 00:00:00 / 2026-11-13 00:00:00', 'partitions view: date-time bounds');
CALL partman.show_partition_name('t.ev', '2026-11-12 10:00:00');
CALL tap.query_is('SELECT partition_name FROM partman.partman_result', 'p20261112', 'show_partition_name');

-- retention by DROP: 2026-11-14 12:00 UTC - 2 day = 11-12 12:00
UPDATE partman.part_config SET retention = '2 day', retention_keep_table = 0 WHERE table_name = 'ev';
CALL tap.set_now('2026-11-14 09:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'ev', 'p20261112,p20261113,p20261114,p20261115,p20261116,pmax', 'retention dropped the expired partitions');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '1', 'rows of the dropped partitions are gone');

-- retention by exchange
UPDATE partman.part_config SET retention_keep_table = 1, retention_schema = 't_archive' WHERE table_name = 'ev';
CALL tap.set_now('2026-11-16 09:00:00');
CALL partman.run_maintenance();
CALL tap.has_table('t_archive', 'ev_p20261112', 'archive table for the expired partition');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.ev_p20261112', '1', 'archive table holds the row');
CALL tap.partitions_are('t', 'ev', 'p20261114,p20261115,p20261116,p20261117,p20261118,pmax', 'layout after the exchange');

-- pmax repair
INSERT INTO t.ev (ts) VALUES (1795341600000);
CALL partman.run_maintenance();
CALL tap.log_count_is('t.ev', 'check_pmax', 'alert', 2, 'pmax alerts logged: rows beyond the layout at adoption, then the repair');
CALL tap.partition_rows_is('t', 'ev', 'p20261122', 1, 'pmax repaired: the row has its own partition');

-- manual create and drop, gap fill, dump
CALL partman.create_partition_time('t.ev', '2026-11-25 00:00:00');
CALL tap.partition_bound_is('t', 'ev', 'p20261125', '1795651200000', 'create_partition_time: exact bound');
CALL partman.drop_partition_time('t.ev', '1 day', 0, NULL, 0);
CALL tap.hasnt_partition('t', 'ev', 'p20261114', 'drop_partition_time: expired partition gone');
CALL tap.has_partition('t', 'ev', 'p20261115', 'drop_partition_time: the next one stays');
ALTER TABLE t.ev REORGANIZE PARTITION p20261116, p20261117 INTO (PARTITION pwide VALUES LESS THAN (1794960000000));
CALL partman.partition_gap_fill('t.ev', 0);
CALL tap.has_partition('t', 'ev', 'p20261116', 'gap fill: first piece');
CALL tap.partition_bound_is('t', 'ev', 'p20261117', '1794960000000', 'gap fill: last piece ends at the old bound');
CALL partman.dump_partitioned_table_definition('t.ev');
CALL tap.query_is('SELECT statement LIKE ''PARTITION BY RANGE COLUMNS(`ts`) (PARTITION `p20261115` VALUES LESS THAN (1794787200000)%'' FROM partman.partman_result WHERE kind = ''partition_by''',
                  '1', 'dump: integer bounds');
CALL tap.query_is('SELECT statement LIKE ''%"epoch": "milliseconds"%'' FROM partman.partman_result WHERE kind = ''create_partition''', '1', 'dump: epoch option');

-- ---- seconds on an INT UNSIGNED, microseconds on a BIGINT ---------------------------------------
CALL tap.set_now('2026-11-10 09:00:00');
CREATE TABLE t.sec (id BIGINT NOT NULL AUTO_INCREMENT, ts INT UNSIGNED NOT NULL, PRIMARY KEY (id, ts))
  PARTITION BY RANGE COLUMNS (ts) (PARTITION p20261110 VALUES LESS THAN (1794355200), PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.sec', 'ts', '1 day', '{"epoch": "seconds", "premake": 1}');
CALL tap.partitions_are('t', 'sec', 'p20261110,p20261111,pmax', 'seconds: adopted and premade');
CALL tap.partition_bound_is('t', 'sec', 'p20261111', '1794441600', 'seconds: bound');
CREATE TABLE t.mic (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL, PRIMARY KEY (id, ts))
  PARTITION BY RANGE COLUMNS (ts) (PARTITION p20261110 VALUES LESS THAN (1794355200000000), PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.mic', 'ts', '1 day', '{"epoch": "microseconds", "premake": 1}');
CALL tap.partition_bound_is('t', 'mic', 'p20261111', '1794441600000000', 'microseconds: bound');

-- ---- rejections ----------------------------------------------------------------------------------
CREATE TABLE t.r1 (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL, c DATETIME NOT NULL, PRIMARY KEY (id, ts))
  PARTITION BY RANGE COLUMNS (ts) (PARTITION p1 VALUES LESS THAN (1794355200000), PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.create_partition(''t.r1'', ''ts'', ''1 day'', ''{"epoch": "milliseconds", "premake": 1, "pmax": false}'')',
                   '^partman: option pmax false: the table has a MAXVALUE partition', 'pmax false on a layout with pmax');
CALL tap.throws_ok('CALL partman.create_partition(''t.r1'', ''c'', ''1 day'', ''{"epoch": "seconds", "premake": 1}'')',
                   '^partman: option epoch needs an integer column', 'epoch on a DATETIME column');
CALL tap.throws_ok('CALL partman.create_partition(''t.r1'', ''ts'', ''1 day'', ''{"epoch": "seconds", "uuid": "v7"}'')',
                   '^partman: options uuid and epoch cannot be used together', 'uuid with epoch');
CALL tap.throws_ok('CALL partman.create_partition(''t.r1'', ''ts'', ''1 day'', ''{"epoch": "fortnights"}'')',
                   '^partman: option epoch must be one of', 'unknown unit');
CREATE TABLE t.r2 (id BIGINT NOT NULL AUTO_INCREMENT, ts INT NOT NULL, PRIMARY KEY (id, ts))
  PARTITION BY RANGE COLUMNS (ts) (PARTITION p1 VALUES LESS THAN (1794355200), PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.create_partition(''t.r2'', ''ts'', ''1 day'', ''{"epoch": "milliseconds", "premake": 1}'')',
                   '^partman: option epoch: milliseconds values up to the year 2100', 'unit that does not fit the column');
CREATE TABLE t.r3 (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL, PRIMARY KEY (id, ts))
  PARTITION BY RANGE COLUMNS (ts) (PARTITION p1 VALUES LESS THAN (1794355200000), PARTITION p2 VALUES LESS THAN (1794441600000));
CALL tap.throws_ok('CALL partman.create_partition(''t.r3'', ''ts'', ''1 day'', ''{"epoch": "milliseconds", "premake": 1}'')',
                   '^partman: last partition must be pmax', 'no pmax partition refused');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name IN (''r1'', ''r2'', ''r3'')', '0', 'nothing registered after the refusals');

SET SESSION time_zone = SYSTEM;
CALL tap.finish();
