-- time partitioning on an integer column holding Unix nanoseconds (option epoch): RANGE COLUMNS(col) with
-- integer bounds computed in UTC, whatever the session time zone (the session runs at -03:00 or +09:00 here).
CALL tap.plan(40);
SET SESSION time_zone = '-03:00';
-- 2026-11-10 12:00:00 UTC
CALL tap.set_now('2026-11-10 09:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL,
  payload VARCHAR(32), PRIMARY KEY (id, ts));
CALL tap.lives_ok('CALL partman.create_partition(''t.ev'', ''ts'', ''1 day'', ''{"epoch": "nanoseconds", "premake": 3}'')', 'create_partition with epoch nanoseconds');
CALL tap.partitions_are('t', 'ev', 'p20261110,p20261111,p20261112,p20261113,pmax', 'names are the UTC dates');
CALL tap.partition_bound_is('t', 'ev', 'p20261110', '1794355200000000000', 'first bound: 2026-11-11 00:00 UTC');
CALL tap.partition_bound_is('t', 'ev', 'p20261113', '1794614400000000000', 'last bound: 2026-11-14 00:00 UTC');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_type, partition_method, epoch, control_type) FROM partman.part_config WHERE table_name = ''ev''',
                  'time|range_int_epoch|nanoseconds|bigint', 'method, unit and column type stored');
CALL tap.query_is('SELECT LOWER(MAX(PARTITION_EXPRESSION)) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''',
                  '`ts`', 'RANGE COLUMNS on the integer column');

INSERT INTO t.ev (ts) VALUES (1794297600000000000), (1794355200000000000), (1794441599999999999), (1794614399999999999);
CALL tap.partition_rows_is('t', 'ev', 'p20261110', 1, 'row before the first bound');
CALL tap.partition_rows_is('t', 'ev', 'p20261111', 2, 'a row on the bound goes to the next partition');
CALL tap.partition_rows_is('t', 'ev', 'p20261113', 1, 'last unit of the last day');
CALL tap.partition_rows_is('t', 'ev', 'pmax', 0, 'pmax empty');

-- maintenance advances the layout; premake counts from now in UTC
CALL tap.set_now('2026-11-12 09:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance two days later');
CALL tap.partitions_are('t', 'ev', 'p20261110,p20261111,p20261112,p20261113,p20261114,p20261115,pmax', 'premake keeps 3 ahead');
CALL tap.partition_bound_is('t', 'ev', 'p20261115', '1794787200000000000', 'new bound is exact (2026-11-16 00:00 UTC)');

-- 2026-11-13 09:00 at +09:00 is 2026-11-13 00:00 UTC (still 11-12 at -03:00): the layout follows UTC
SET SESSION time_zone = '+09:00';
CALL tap.set_now('2026-11-13 09:00:00');
CALL partman.run_maintenance();
CALL tap.partition_bound_is('t', 'ev', 'p20261116', '1794873600000000000', 'a +09:00 session gives the same boundaries (premake from UTC 11-13)');
SET SESSION time_zone = '-03:00';

-- show_partitions, show_partition_*, the views and the status view convert the bounds to date-times in UTC
CALL partman.show_partitions('t.ev', 'ASC');
CALL tap.query_is('SELECT CONCAT(lower_bound IS NULL, ''/'', upper_bound) FROM partman.partman_result WHERE partition_name = ''p20261110''',
                  '1/2026-11-11 00:00:00', 'show_partitions: first partition');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound IS NULL) FROM partman.partman_result WHERE partition_name = ''pmax''',
                  '2026-11-17 00:00:00 / 1', 'show_partitions: pmax lower bound');
CALL tap.query_is('SELECT GROUP_CONCAT(partition_name) FROM partman.partman_result WHERE is_current = 1', 'p20261113', 'show_partitions: current partition in UTC');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.`partitions` WHERE table_name = ''ev'' AND partition_name = ''p20261112''',
                  '2026-11-12 00:00:00 / 2026-11-13 00:00:00', 'partitions view: date-time bounds');
CALL partman.show_partition_info('t.ev', 'p20261112');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.partman_result',
                  '2026-11-12 00:00:00 / 2026-11-13 00:00:00', 'show_partition_info: date-time bounds');
CALL partman.show_partition_name('t.ev', '2026-11-12 10:00:00');
CALL tap.query_is('SELECT partition_name FROM partman.partman_result', 'p20261112', 'show_partition_name: by UTC date-time');
CALL tap.query_is('SELECT CONCAT(`partitions`, ''/'', premade) FROM partman.status WHERE table_name = ''ev''', '8/3', 'status view: premade counted in UTC');

-- retention by DROP: cut = now - 2 day = 2026-11-12 12:00 UTC (a partition expires when its bound is at or below the cut)
UPDATE partman.part_config SET retention = '2 day', retention_keep_table = 0 WHERE table_name = 'ev';
CALL tap.set_now('2026-11-14 09:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'ev', 'p20261112,p20261113,p20261114,p20261115,p20261116,p20261117,pmax', 'retention dropped the expired partitions');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '1', 'rows of the dropped partitions are gone');

-- retention by exchange into the archive schema
UPDATE partman.part_config SET retention_keep_table = 1, retention_schema = 't_archive' WHERE table_name = 'ev';
CALL tap.set_now('2026-11-16 09:00:00');
CALL partman.run_maintenance();
CALL tap.has_table('t_archive', 'ev_p20261113', 'archive table for the expired partition');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.ev_p20261113', '1', 'archive table holds the row');
CALL tap.partitions_are('t', 'ev', 'p20261114,p20261115,p20261116,p20261117,p20261118,p20261119,pmax', 'layout after the exchange');

-- pmax repair: a row beyond the last bound
INSERT INTO t.ev (ts) VALUES (1795428000000000000);
CALL tap.partition_rows_is('t', 'ev', 'pmax', 1, 'row landed in pmax');
CALL partman.run_maintenance();
CALL tap.log_count_is('t.ev', 'check_pmax', 'alert', 1, 'pmax alert logged');
CALL tap.partition_rows_is('t', 'ev', 'p20261123', 1, 'pmax repaired: the row has its own partition');
CALL tap.partition_rows_is('t', 'ev', 'pmax', 0, 'pmax empty again');

-- manual create and drop (the value is UTC)
CALL partman.create_partition_time('t.ev', '2026-11-25 00:00:00');
CALL tap.partition_bound_is('t', 'ev', 'p20261125', '1795651200000000000', 'create_partition_time: exact bound');
CALL tap.has_partition('t', 'ev', 'p20261124', 'create_partition_time: intermediate partition');
CALL partman.drop_partition_time('t.ev', '1 day', 0, NULL, 0);
CALL tap.hasnt_partition('t', 'ev', 'p20261114', 'drop_partition_time: expired partition gone');
CALL tap.has_partition('t', 'ev', 'p20261115', 'drop_partition_time: the next one stays');

-- gap fill: two partitions merged by hand are split again
ALTER TABLE t.ev REORGANIZE PARTITION p20261116, p20261117 INTO (PARTITION pwide VALUES LESS THAN (1794960000000000000));
CALL partman.partition_gap_fill('t.ev', 0);
CALL tap.has_partition('t', 'ev', 'p20261116', 'gap fill: first piece');
CALL tap.has_partition('t', 'ev', 'p20261117', 'gap fill: second piece');
CALL tap.partition_bound_is('t', 'ev', 'p20261117', '1794960000000000000', 'gap fill: last piece ends at the old bound');

-- infinite_time_partitions = 0: premake counts from the newest row, MAX(col) converted
CALL tap.set_now('2026-11-10 09:00:00');
CREATE TABLE t.fin (id BIGINT NOT NULL AUTO_INCREMENT, ts BIGINT NOT NULL, PRIMARY KEY (id, ts));
CALL partman.create_partition('t.fin', 'ts', '1 day', '{"epoch": "nanoseconds", "premake": 2, "infinite_time_partitions": false}');
INSERT INTO t.fin (ts) VALUES (1794477600000000000);
CALL tap.set_now('2026-11-20 09:00:00');
CALL partman.run_maintenance_table('t.fin', NULL, FALSE);
CALL tap.partitions_are('t', 'fin', 'p20261110,p20261111,p20261112,p20261113,p20261114,pmax', 'flag 0: premake 2 past the newest row (11-12)');

-- the dump keeps the integer bounds and the epoch option
CALL partman.dump_partitioned_table_definition('t.fin');
CALL tap.query_is('SELECT statement LIKE ''PARTITION BY RANGE COLUMNS(`ts`) (PARTITION `p20261110` VALUES LESS THAN (1794355200000000000)%'' FROM partman.partman_result WHERE kind = ''partition_by''',
                  '1', 'dump: integer bounds');
CALL tap.query_is('SELECT statement LIKE ''%"epoch": "nanoseconds"%'' FROM partman.partman_result WHERE kind = ''create_partition''',
                  '1', 'dump: epoch option');

SET SESSION time_zone = SYSTEM;
CALL tap.finish();
