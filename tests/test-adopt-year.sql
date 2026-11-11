-- adopting a yearly layout PARTITION BY RANGE (YEAR(col)): part_config, premake, retention, inspection,
-- dry run, manual operations and the rejections. Bounds are integers (the year after the partition's).
CALL tap.plan(43);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');

CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, payload VARCHAR(32),
  PRIMARY KEY (id, created))
  PARTITION BY RANGE (YEAR(created)) (
    PARTITION p2024 VALUES LESS THAN (2025),
    PARTITION p2025 VALUES LESS THAN (2026),
    PARTITION p2026 VALUES LESS THAN (2027),
    PARTITION pmax VALUES LESS THAN (MAXVALUE));
INSERT INTO t.ev (created) VALUES ('2024-03-01 10:00:00'), ('2025-12-31 23:59:59'), ('2026-11-10 08:00:00');

CALL tap.lives_ok('CALL partman.create_partition(''t.ev'', ''created'', ''1 year'', ''{"premake": 2}'')', 'adopt a YEAR layout');
CALL tap.query_is('SELECT CONCAT_WS(''|'', partition_type, partition_method, epoch, has_pmax, control_type, partition_interval) FROM partman.part_config WHERE table_name = ''ev''',
                  'time|range_year|none|1|datetime|1 year', 'part_config: method range_year');
CALL tap.partitions_are('t', 'ev', 'p2024,p2025,p2026,p2027,p2028,pmax', 'premake 2 years ahead');
CALL tap.partition_bound_is('t', 'ev', 'p2026', '2027', 'existing bound untouched');
CALL tap.partition_bound_is('t', 'ev', 'p2027', '2028', 'new bound');
CALL tap.partition_bound_is('t', 'ev', 'p2028', '2029', 'last bound');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '3', 'rows untouched by the adoption');
INSERT INTO t.ev (created) VALUES ('2027-01-01 00:00:00'), ('2028-12-31 23:59:59');
CALL tap.partition_rows_is('t', 'ev', 'p2025', 1, 'a row of 2025-12-31 is in 2025');
CALL tap.partition_rows_is('t', 'ev', 'p2027', 1, 'January 1st goes to the next year');
CALL tap.partition_rows_is('t', 'ev', 'p2028', 1, 'last second of the last year');

-- maintenance advances the layout
CALL tap.set_now('2028-02-01 09:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance two years later');
CALL tap.partitions_are('t', 'ev', 'p2024,p2025,p2026,p2027,p2028,p2029,p2030,pmax', 'premake keeps 2 ahead');
CALL tap.partition_bound_is('t', 'ev', 'p2030', '2031', 'new bound is exact');

-- dry run
CALL tap.set_now('2029-03-01 09:00:00');
CALL partman.run_maintenance_table('t.ev', NULL, TRUE);
CALL tap.partition_count_is('t', 'ev', 8, 'dry run: layout unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''ev'' AND status = ''dry_run'' AND statement LIKE ''%PARTITION `p2031` VALUES LESS THAN (2032)%''',
                  '1', 'dry run: statement with the year bound logged');
CALL partman.run_maintenance_table('t.ev', NULL, FALSE);
CALL tap.has_partition('t', 'ev', 'p2031', 'real run creates it');

-- inspection: date-time bounds on the 1st of January
CALL partman.show_partitions('t.ev', 'ASC');
CALL tap.query_is('SELECT CONCAT(lower_bound IS NULL, ''/'', upper_bound) FROM partman.partman_result WHERE partition_name = ''p2024''',
                  '1/2025-01-01 00:00:00', 'show_partitions: first partition');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.partman_result WHERE partition_name = ''p2028''',
                  '2028-01-01 00:00:00 / 2029-01-01 00:00:00', 'show_partitions: bounds converted');
CALL tap.query_is('SELECT GROUP_CONCAT(partition_name) FROM partman.partman_result WHERE is_current = 1', 'p2029', 'show_partitions: current partition');
CALL tap.query_is('SELECT CONCAT(lower_bound, '' / '', upper_bound) FROM partman.`partitions` WHERE table_name = ''ev'' AND partition_name = ''p2028''',
                  '2028-01-01 00:00:00 / 2029-01-01 00:00:00', 'partitions view');
CALL partman.show_partition_name('t.ev', '2027-07-01 00:00:00');
CALL tap.query_is('SELECT partition_name FROM partman.partman_result', 'p2027', 'show_partition_name');
CALL tap.query_is('SELECT CONCAT(`partitions`, ''/'', premade) FROM partman.status WHERE table_name = ''ev''', '9/2', 'status view');

-- retention by DROP: cut = 2030-06-01 - 2 year = 2028-06-01; the years that ended by then go
UPDATE partman.part_config SET retention = '2 year', retention_keep_table = 0 WHERE table_name = 'ev';
CALL tap.set_now('2030-06-01 09:00:00');
CALL partman.run_maintenance();
CALL tap.query_is('SELECT GROUP_CONCAT(PARTITION_NAME ORDER BY PARTITION_ORDINAL_POSITION) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''',
                  'p2028,p2029,p2030,p2031,p2032,pmax', 'retention dropped 2024 to 2027');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '1', 'rows of the dropped partitions are gone');

-- retention by exchange
UPDATE partman.part_config SET retention_keep_table = 1, retention_schema = 't_archive' WHERE table_name = 'ev';
CALL tap.set_now('2031-06-01 09:00:00');
CALL partman.run_maintenance();
CALL tap.has_table('t_archive', 'ev_p2028', 'archive table for the expired partition');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.ev_p2028', '1', 'archive table holds the row');
CALL tap.hasnt_partition('t', 'ev', 'p2028', 'partition gone from the parent');

-- pmax repair
INSERT INTO t.ev (created) VALUES ('2036-05-05 10:00:00');
CALL tap.partition_rows_is('t', 'ev', 'pmax', 1, 'row landed in pmax');
CALL partman.run_maintenance();
CALL tap.log_count_is('t.ev', 'check_pmax', 'alert', 1, 'pmax alert logged');
CALL tap.partition_rows_is('t', 'ev', 'p2036', 1, 'pmax repaired');
CALL tap.partition_rows_is('t', 'ev', 'pmax', 0, 'pmax empty again');

-- manual create, drop and gap fill
CALL partman.create_partition_time('t.ev', '2039-01-01 00:00:00');
CALL tap.partition_bound_is('t', 'ev', 'p2038', '2039', 'create_partition_time: exact bound');
CALL partman.drop_partition_time('t.ev', '1 year', 0, NULL, 0);
CALL tap.hasnt_partition('t', 'ev', 'p2029', 'drop_partition_time: expired partition gone');
ALTER TABLE t.ev REORGANIZE PARTITION p2033, p2034 INTO (PARTITION pwide VALUES LESS THAN (2035));
CALL partman.partition_gap_fill('t.ev', 0);
CALL tap.has_partition('t', 'ev', 'p2033', 'gap fill: first piece');
CALL tap.partition_bound_is('t', 'ev', 'p2034', '2035', 'gap fill: last piece ends at the old bound');

CALL partman.dump_partitioned_table_definition('t.ev');
CALL tap.query_is('SELECT statement LIKE ''PARTITION BY RANGE (year(`created`)) (PARTITION `p2030` VALUES LESS THAN (2031)%'' FROM partman.partman_result WHERE kind = ''partition_by''',
                  '1', 'dump: RANGE (YEAR(col)) with integer bounds');

-- a DATE column
CALL tap.set_now('2026-11-10 12:00:00');
CREATE TABLE t.d (d DATE NOT NULL, n INT)
  PARTITION BY RANGE (YEAR(d)) (PARTITION p2026 VALUES LESS THAN (2027), PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL partman.create_partition('t.d', 'd', '1 year', '{"premake": 1}');
CALL tap.partitions_are('t', 'd', 'p2026,p2027,pmax', 'DATE column adopted');
CALL partman.show_partitions('t.d', 'ASC');
CALL tap.query_is('SELECT upper_bound FROM partman.partman_result WHERE partition_name = ''p2027''', '2028-01-01', 'DATE column: date bounds');

-- rejections
CREATE TABLE t.r1 (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE (YEAR(created)) (PARTITION p1 VALUES LESS THAN (2027), PARTITION pmax VALUES LESS THAN (MAXVALUE));
CALL tap.throws_ok('CALL partman.create_partition(''t.r1'', ''created'', ''1 month'', ''{"premake": 1}'')',
                   '^partman: interval 1 month does not fit a YEAR layout', 'month interval refused');
CALL tap.throws_ok('CALL partman.create_partition(''t.r1'', ''created'', ''1 day'', ''{"premake": 1}'')',
                   '^partman: interval 1 day does not fit a YEAR layout', 'day interval refused');
CALL tap.throws_ok('CALL partman.create_partition(''t.r1'', ''created'', ''1 year'', ''{"premake": 1, "pmax": false}'')',
                   '^partman: option pmax false: the table has a MAXVALUE partition', 'pmax false on a layout with pmax');
CREATE TABLE t.r2 (id BIGINT NOT NULL AUTO_INCREMENT, created DATETIME NOT NULL, PRIMARY KEY (id, created))
  PARTITION BY RANGE (YEAR(created)) (PARTITION p1 VALUES LESS THAN (2027), PARTITION p2 VALUES LESS THAN (2028));
CALL tap.throws_ok('CALL partman.create_partition(''t.r2'', ''created'', ''1 year'', ''{"premake": 1}'')',
                   '^partman: last partition must be pmax', 'no pmax partition refused');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name IN (''r1'', ''r2'')', '0', 'nothing registered after the refusals');

CALL tap.finish();
