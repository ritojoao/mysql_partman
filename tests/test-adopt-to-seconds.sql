-- adopting an hourly layout PARTITION BY RANGE (TO_SECONDS(col)): part_config, premake, retention, inspection,
-- dry run, manual operations and the rejections. Bounds are integers (TO_SECONDS of the boundary).
CALL tap.plan(42);
CALL tap.set_now('2026-11-10 12:30:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, payload VARCHAR(32),
  PRIMARY KEY (id, created))
  PARTITION BY RANGE (TO_SECONDS(created)) (
    PARTITION p20261110_100000 VALUES LESS THAN (TO_SECONDS('2026-11-10 11:00:00')),
    PARTITION p20261110_110000 VALUES LESS THAN (TO_SECONDS('2026-11-10 12:00:00')),
    PARTITION p20261110_120000 VALUES LESS THAN (TO_SECONDS('2026-11-10 13:00:00')),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
INSERT INTO t.ev (created) VALUES ('2026-11-10 10:15:00'), ('2026-11-10 11:59:59'), ('2026-11-10 12:10:00');

CALL tap.lives_ok('CALL partman.create_partition(''t.ev'', ''created'', ''1 hour'', ''{"premake": 3}'')', 'adopt a TO_SECONDS layout');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_type, partition_method, epoch, has_pmax, control_type, partition_interval) FROM partman.part_config WHERE table_name = ''ev''',
                  'time|range_to_seconds|none|1|datetime|1 hour', 'part_config: method range_to_seconds');
CALL tap.partitions_are('t', 'ev',
  'p20261110_100000,p20261110_110000,p20261110_120000,p20261110_130000,p20261110_140000,p20261110_150000,pmax', 'premake 3 hours ahead');
CALL tap.partition_bound_is('t', 'ev', 'p20261110_120000', '63961534800', 'existing bound untouched');
CALL tap.partition_bound_is('t', 'ev', 'p20261110_130000', '63961538400', 'new bound: 14:00:00');
CALL tap.partition_bound_is('t', 'ev', 'p20261110_150000', '63961545600', 'last bound: 16:00:00');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '3', 'rows untouched by the adoption');
CALL tap.partition_rows_is('t', 'ev', 'p20261110_110000', 1, '11:59:59 is in the hour before the bound');
INSERT INTO t.ev (created) VALUES ('2026-11-10 13:00:00'), ('2026-11-10 15:59:59');
CALL tap.partition_rows_is('t', 'ev', 'p20261110_120000', 1, 'the 12:10 row stays in its hour');
CALL tap.partition_rows_is('t', 'ev', 'p20261110_130000', 1, 'hh:00:00 goes to the next partition');
CALL tap.partition_rows_is('t', 'ev', 'p20261110_150000', 1, 'last second of the last hour');

-- maintenance advances the layout
CALL tap.set_now('2026-11-10 14:05:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance two hours later');
CALL tap.partition_count_is('t', 'ev', 9, 'premake keeps 3 ahead (through 17:00)');
CALL tap.partition_bound_is('t', 'ev', 'p20261110_170000', '63961552800', 'new bound is exact (18:00:00)');

-- dry run
CALL tap.set_now('2026-11-10 15:05:00');
CALL partman.run_maintenance_table('t.ev', NULL, TRUE);
CALL tap.partition_count_is('t', 'ev', 9, 'dry run: layout unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ev'' AND status = ''dry_run'' AND statement LIKE ''%PARTITION `p20261110_180000` VALUES LESS THAN (63961556400)%''',
                  '1', 'dry run: statement with the TO_SECONDS bound logged');
CALL partman.run_maintenance_table('t.ev', NULL, FALSE);
CALL tap.has_partition('t', 'ev', 'p20261110_180000', 'real run creates it');

-- inspection: date-time bounds
CALL partman.show_partitions('t.ev', 'ASC');
CALL tap.query_is('SELECT CONCAT(lower_bound IS NULL, ''/'', upper_bound) FROM partman.partman_result WHERE partition_name = ''p20261110_100000''',
                  '1/2026-11-10 11:00:00', 'show_partitions: first partition');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.partman_result WHERE partition_name = ''p20261110_140000''',
                  '2026-11-10 14:00:00 / 2026-11-10 15:00:00', 'show_partitions: bounds converted');
CALL tap.query_is('SELECT GROUP_CONCAT(partition_name) FROM partman.partman_result WHERE is_current = 1', 'p20261110_150000', 'show_partitions: current partition');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.`partitions` WHERE table_name = ''ev'' AND partition_name = ''p20261110_140000''',
                  '2026-11-10 14:00:00 / 2026-11-10 15:00:00', 'partitions view');
CALL partman.show_partition_name('t.ev', '2026-11-10 14:59:59');
CALL tap.query_is('SELECT partition_name FROM partman.partman_result', 'p20261110_140000', 'show_partition_name');
CALL tap.query_is('SELECT CONCAT(`partitions`, ''/'', premade) FROM partman.status WHERE table_name = ''ev''', '10/3', 'status view');

-- retention by DROP: cut = 2026-11-10 18:30 - 3 hour = 15:30
UPDATE partman.part_config SET retention = '3 hour', retention_keep_table = 0 WHERE table_name = 'ev';
CALL tap.set_now('2026-11-10 18:30:00');
CALL partman.run_maintenance();
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''',
                  'p20261110_150000,p20261110_160000,p20261110_170000,p20261110_180000,p20261110_190000,p20261110_200000,p20261110_210000,pmax',
                  'retention dropped the hours that ended by 15:30');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '1', 'rows of the dropped partitions are gone');

-- retention by exchange
UPDATE partman.part_config SET retention_keep_table = 1, retention_schema = 't_archive' WHERE table_name = 'ev';
CALL tap.set_now('2026-11-10 21:30:00');
CALL partman.run_maintenance();
CALL tap.has_table('t_archive', 'ev_p20261110_150000', 'archive table for the expired partition');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.ev_p20261110_150000', '1', 'archive table holds the row');
CALL tap.hasnt_partition('t', 'ev', 'p20261110_150000', 'partition gone from the parent');

-- pmax repair
INSERT INTO t.ev (created) VALUES ('2026-11-11 05:10:00');
CALL tap.partition_rows_is('t', 'ev', 'pmax', 1, 'row landed in pmax');
CALL partman.run_maintenance();
CALL tap.log_count_is('t.ev', 'check_pmax', 'alert', 1, 'pmax alert logged');
CALL tap.partition_rows_is('t', 'ev', 'p20261111_050000', 1, 'pmax repaired');
CALL tap.partition_rows_is('t', 'ev', 'pmax', 0, 'pmax empty again');

-- manual create, gap fill
CALL partman.create_partition_time('t.ev', '2026-11-11 08:00:00');
CALL tap.partition_bound_is('t', 'ev', 'p20261111_070000', '63961603200', 'create_partition_time: exact bound (08:00:00)');
ALTER TABLE t.ev REORGANIZE PARTITION p20261110_220000, p20261110_230000 INTO (PARTITION pwide VALUES LESS THAN (TO_SECONDS('2026-11-11 00:00:00')));
CALL partman.partition_gap_fill('t.ev', 0);
CALL tap.has_partition('t', 'ev', 'p20261110_220000', 'gap fill: first piece');
CALL tap.partition_bound_is('t', 'ev', 'p20261110_230000', '63961574400', 'gap fill: last piece ends at the old bound');

CALL partman.dump_partitioned_table_definition('t.ev');
CALL tap.query_is('SELECT statement LIKE ''PARTITION BY RANGE (to_seconds(`created`)) (PARTITION `p20261110_180000` VALUES LESS THAN (63961556400)%'' FROM partman.partman_result WHERE kind = ''partition_by''',
                  '1', 'dump: RANGE (TO_SECONDS(col)) with integer bounds');

-- a daily interval on a TO_SECONDS layout
CREATE TABLE t.dd (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE (TO_SECONDS(created)) (
    PARTITION p20261110 VALUES LESS THAN (TO_SECONDS('2026-11-11')),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.set_now('2026-11-10 12:00:00');
CALL partman.create_partition('t.dd', 'created', '1 day', '{"premake": 2}');
CALL tap.partitions_are('t', 'dd', 'p20261110,p20261111,p20261112,pmax', 'daily interval on TO_SECONDS');
CALL tap.partition_bound_is('t', 'dd', 'p20261112', '63961747200', 'daily bound');

-- rejections
CREATE TABLE t.r1 (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE (TO_SECONDS(created)) (PARTITION p1 VALUES LESS THAN (63961574400), PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.create_partition(''t.r1'', ''created'', ''5 hour'', ''{"premake": 1}'')',
                   '^partman: interval 5 hour must divide 1440 minutes', 'interval that does not divide the day');
CALL tap.throws_ok('CALL partman.create_partition(''t.r1'', ''created'', ''1 hour'', ''{"premake": 1, "pmax": false}'')',
                   '^partman: option pmax false: the table has a MAXVALUE partition', 'pmax false on a layout with pmax');
CREATE TABLE t.r2 (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE (TO_SECONDS(created)) (PARTITION p1 VALUES LESS THAN (63961574400), PARTITION p2 VALUES LESS THAN (63961660800));
CALL tap.throws_ok('CALL partman.create_partition(''t.r2'', ''created'', ''1 hour'', ''{"premake": 1}'')',
                   '^partman: last partition must be pmax', 'no pmax partition refused');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name IN (''r1'', ''r2'')', '0', 'nothing registered after the refusals');

CALL tap.finish();
