-- adopting a daily layout PARTITION BY RANGE (TO_DAYS(col)): part_config, premake, retention, inspection,
-- dry run, manual operations and the rejections. Bounds are integers (TO_DAYS of the boundary day).
CALL tap.plan(50);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, payload VARCHAR(32),
  PRIMARY KEY (id, created))
  PARTITION BY RANGE (TO_DAYS(created)) (
    PARTITION p20261108 VALUES LESS THAN (TO_DAYS('2026-11-09')),
    PARTITION p20261109 VALUES LESS THAN (TO_DAYS('2026-11-10')),
    PARTITION p20261110 VALUES LESS THAN (TO_DAYS('2026-11-11')),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
INSERT INTO t.ev (created) VALUES ('2026-11-08 10:00:00'), ('2026-11-09 23:59:59'), ('2026-11-10 08:00:00');

CALL tap.lives_ok('CALL partman.create_partition(''t.ev'', ''created'', ''1 day'', ''{"premake": 3}'')', 'adopt a TO_DAYS layout');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_type, partition_method, epoch, has_pmax, control_type, partition_interval) FROM partman.part_config WHERE table_name = ''ev''',
                  'time|range_to_days|none|1|datetime|1 day', 'part_config: method range_to_days, pmax present');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ev'' AND action = ''create_parent'' AND message = ''adopted existing partition layout''',
                  '1', 'adoption logged');
CALL tap.partitions_are('t', 'ev', 'p20261108,p20261109,p20261110,p20261111,p20261112,p20261113,pmax', 'premake 3 ahead of today');
CALL tap.partition_bound_is('t', 'ev', 'p20261110', '740296', 'existing bound untouched');
CALL tap.partition_bound_is('t', 'ev', 'p20261111', '740297', 'new bound: TO_DAYS(2026-11-12)');
CALL tap.partition_bound_is('t', 'ev', 'p20261113', '740299', 'last bound: TO_DAYS(2026-11-14)');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '3', 'rows untouched by the adoption');
CALL tap.partition_rows_is('t', 'ev', 'p20261109', 1, 'a row of 23:59:59 is in the day before the bound');

INSERT INTO t.ev (created) VALUES ('2026-11-11 00:00:00'), ('2026-11-13 23:59:59');
CALL tap.partition_rows_is('t', 'ev', 'p20261111', 1, 'midnight goes to the next partition');
CALL tap.partition_rows_is('t', 'ev', 'p20261113', 1, 'last second of the last day');

-- maintenance advances the layout
CALL tap.set_now('2026-11-12 09:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance two days later');
CALL tap.partitions_are('t', 'ev', 'p20261108,p20261109,p20261110,p20261111,p20261112,p20261113,p20261114,p20261115,pmax', 'premake keeps 3 ahead');
CALL tap.partition_bound_is('t', 'ev', 'p20261115', '740301', 'new bound is exact');

-- dry run: the statement is logged and nothing changes
CALL tap.set_now('2026-11-13 09:00:00');
CALL partman.run_maintenance_table('t.ev', NULL, TRUE);
CALL tap.partition_count_is('t', 'ev', 9, 'dry run: layout unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ev'' AND status = ''dry_run'' AND statement LIKE ''%REORGANIZE PARTITION pmax%PARTITION `p20261116` VALUES LESS THAN (740302)%''',
                  '1', 'dry run: statement with the TO_DAYS bound logged');
CALL partman.run_maintenance_table('t.ev', NULL, FALSE);
CALL tap.has_partition('t', 'ev', 'p20261116', 'real run creates it');

-- show_partitions and the views: date-time bounds
CALL partman.show_partitions('t.ev', 'ASC');
CALL tap.query_is('SELECT CONCAT(lower_bound IS NULL, ''/'', upper_bound) FROM partman.partman_result WHERE partition_name = ''p20261108''',
                  '1/2026-11-09 00:00:00', 'show_partitions: first partition');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.partman_result WHERE partition_name = ''p20261112''',
                  '2026-11-12 00:00:00 / 2026-11-13 00:00:00', 'show_partitions: bounds converted');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound IS NULL) FROM partman.partman_result WHERE partition_name = ''pmax''',
                  '2026-11-17 00:00:00 / 1', 'show_partitions: pmax');
CALL tap.query_is('SELECT GROUP_CONCAT(partition_name) FROM partman.partman_result WHERE is_current = 1', 'p20261113', 'show_partitions: current partition');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.`partitions` WHERE table_name = ''ev'' AND partition_name = ''p20261112''',
                  '2026-11-12 00:00:00 / 2026-11-13 00:00:00', 'partitions view');
CALL partman.show_partition_info('t.ev', 'p20261112');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.partman_result',
                  '2026-11-12 00:00:00 / 2026-11-13 00:00:00', 'show_partition_info');
CALL partman.show_partition_name('t.ev', '2026-11-12 10:00:00');
CALL tap.query_is('SELECT partition_name FROM partman.partman_result', 'p20261112', 'show_partition_name');
CALL tap.query_is('SELECT CONCAT(`partitions`, ''/'', premade) FROM partman.status WHERE table_name = ''ev''', '10/3', 'status view');

-- retention by DROP: cut = 2026-11-14 12:00 - 3 day = 11-11 12:00
UPDATE partman.part_config SET retention = '3 day', retention_keep_table = 0 WHERE table_name = 'ev';
CALL tap.set_now('2026-11-14 12:00:00');
CALL partman.run_maintenance();
CALL tap.partitions_are('t', 'ev', 'p20261111,p20261112,p20261113,p20261114,p20261115,p20261116,p20261117,pmax', 'retention dropped the expired partitions');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '2', 'rows of the dropped partitions are gone');

-- retention by exchange
UPDATE partman.part_config SET retention_keep_table = 1, retention_schema = 't_archive' WHERE table_name = 'ev';
CALL tap.set_now('2026-11-16 12:00:00');
CALL partman.run_maintenance();
CALL tap.has_table('t_archive', 'ev_p20261111', 'archive table for the expired partition');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.ev_p20261111', '1', 'archive table holds the row');
CALL tap.partitions_are('t', 'ev', 'p20261113,p20261114,p20261115,p20261116,p20261117,p20261118,p20261119,pmax', 'layout after the exchange');

-- pmax repair
INSERT INTO t.ev (created) VALUES ('2026-11-22 10:00:00');
CALL tap.partition_rows_is('t', 'ev', 'pmax', 1, 'row landed in pmax');
CALL partman.run_maintenance();
CALL tap.log_count_is('t.ev', 'check_pmax', 'alert', 1, 'pmax alert logged');
CALL tap.partition_rows_is('t', 'ev', 'p20261122', 1, 'pmax repaired');
CALL tap.partition_rows_is('t', 'ev', 'pmax', 0, 'pmax empty again');

-- manual create and drop
CALL partman.create_partition_time('t.ev', '2026-11-25 00:00:00');
CALL tap.partition_bound_is('t', 'ev', 'p20261125', '740311', 'create_partition_time: exact bound');
CALL partman.drop_partition_time('t.ev', '1 day', 0, NULL, 0);
CALL tap.hasnt_partition('t', 'ev', 'p20261113', 'drop_partition_time: expired partition gone');

-- gap fill splits a wide partition into days
ALTER TABLE t.ev REORGANIZE PARTITION p20261116, p20261117 INTO (PARTITION pwide VALUES LESS THAN (740303));
CALL partman.partition_gap_fill('t.ev', 0);
CALL tap.has_partition('t', 'ev', 'p20261116', 'gap fill: first piece');
CALL tap.partition_bound_is('t', 'ev', 'p20261117', '740303', 'gap fill: last piece ends at the old bound');

-- check_default sees pmax, the dump keeps the expression and the integer bounds
CALL partman.check_default(0);
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'check_default: pmax empty');
CALL partman.dump_partitioned_table_definition('t.ev');
CALL tap.query_is('SELECT statement LIKE ''PARTITION BY RANGE (to_days(`created`)) (PARTITION `p20261115` VALUES LESS THAN (740301)%'' FROM partman.partman_result WHERE kind = ''partition_by''',
                  '1', 'dump: RANGE (TO_DAYS(col)) with integer bounds');

-- stop managing: the layout stays
CALL partman.config_cleanup('t.ev');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''ev''', '0', 'config_cleanup');

-- a DATE column
CALL tap.set_now('2026-11-10 12:00:00');
CREATE TABLE t.d (d DATE NOT NULL, n INT)
  PARTITION BY RANGE (TO_DAYS(d)) (
    PARTITION p20261110 VALUES LESS THAN (TO_DAYS('2026-11-11')),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.d', 'd', '1 day', '{"premake": 1}');
CALL tap.partitions_are('t', 'd', 'p20261110,p20261111,pmax', 'DATE column adopted');
CALL partman.show_partitions('t.d', 'ASC');
CALL tap.query_is('SELECT upper_bound FROM partman.partman_result WHERE partition_name = ''p20261111''', '2026-11-12', 'DATE column: date bounds');

-- rejections
CREATE TABLE t.r1 (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE (TO_DAYS(created)) (PARTITION p1 VALUES LESS THAN (740297), PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.create_partition(''t.r1'', ''created'', ''1 hour'', ''{"premake": 1}'')',
                   '^partman: interval 1 hour does not fit a TO_DAYS layout', 'sub-day interval refused');
CALL tap.throws_ok('CALL partman.create_partition(''t.r1'', ''created'', ''1 day'', ''{"premake": 1, "start_partition": "2026-11-01"}'')',
                   '^partman: option start_partition cannot be used on a table that is already partitioned', 'start_partition refused');
CALL tap.throws_ok('CALL partman.create_partition(''t.r1'', ''created'', ''1 day'', ''{"premake": 1, "pmax": false}'')',
                   '^partman: option pmax false: the table has a MAXVALUE partition', 'pmax false on a layout with pmax');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''r1''', '0', 'nothing registered after the refusals');
CREATE TABLE t.r2 (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE (TO_DAYS(created)) (PARTITION p1 VALUES LESS THAN (740297), PARTITION p2 VALUES LESS THAN (740298));
CALL tap.throws_ok('CALL partman.create_partition(''t.r2'', ''created'', ''1 day'', ''{"premake": 1}'')',
                   '^partman: last partition must be pmax', 'no pmax partition refused');
CREATE TABLE t.r3 (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE (TO_DAYS(created) + 1) (PARTITION p1 VALUES LESS THAN (740297), PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.create_partition(''t.r3'', ''created'', ''1 day'', ''{"premake": 1}'')',
                   '^partman: table must be partitioned by RANGE COLUMNS\\(created\\) or RANGE \\(TO_DAYS', 'another expression refused');
CALL tap.throws_ok('CALL partman.create_parent(''t.r1'', ''created'', ''id'', ''10'', 2)',
                   '^partman: id partitioning needs an integer column', 'created is not an id column');

CALL tap.finish();
