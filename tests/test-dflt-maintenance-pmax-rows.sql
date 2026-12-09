-- run_maintenance when pmax already holds rows of the range the new partitions will cover (day and month
-- interval, rows far ahead of the last partition, rows arriving between two runs). Maintenance does not fail,
-- the rows move out of pmax by the REORGANIZE into the partition that covers them, and none is lost,
-- duplicated or changed.
CALL tap.plan(26);
CALL tap.set_now('2026-11-14 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.d (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.m (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.d', 'created_at', '1 day', '{"premake": 2}');
CALL partman.create_partition('t.m', 'created_at', '1 month', '{"premake": 2}');

-- day table: 6 rows, in range of the next premake (2026-11-16/17) and well beyond it (2027-01)
INSERT INTO t.d VALUES (1, '2026-11-14 01:00:00', 10), (2, '2026-11-16 08:00:00', 20), (3, '2026-11-17 23:59:59', 30),
                       (4, '2026-11-20 00:00:00', 40), (5, '2026-11-25 12:00:00', 50), (6, '2027-01-05 12:00:00', 60);
-- month table: rows in the current month, the next two, and 5 months ahead
INSERT INTO t.m VALUES (1, '2026-11-14 01:00:00', 10), (2, '2026-12-31 23:59:59', 20), (3, '2027-01-01 00:00:00', 30),
                       (4, '2027-02-15 12:00:00', 40), (5, '2027-04-30 12:00:00', 50);
CREATE TABLE t.snap_d AS SELECT * FROM t.d;
CREATE TABLE t.snap_m AS SELECT * FROM t.m;
CALL tap.query_is('SELECT COUNT(*) FROM t.d PARTITION (pmax)', '4', 'day table: rows beyond the premake wait in pmax');
CALL tap.query_is('SELECT COUNT(*) FROM t.m PARTITION (pmax)', '2', 'month table: rows beyond the premake wait in pmax');

CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance with rows in pmax');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error''', '0', 'no error logged');
CALL tap.query_is('SELECT CONCAT(COUNT(*), ''/'', COUNT(DISTINCT id), ''/'', SUM(id), ''/'', SUM(v)) FROM t.d', '6/6/21/210', 'day table: count and sums unchanged');
CALL tap.query_is('SELECT CONCAT(COUNT(*), ''/'', COUNT(DISTINCT id), ''/'', SUM(id), ''/'', SUM(v)) FROM t.m', '5/5/15/150', 'month table: count and sums unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM t.snap_d s LEFT JOIN t.d x ON x.id = s.id AND x.created_at = s.created_at AND x.v <=> s.v WHERE x.id IS NULL', '0', 'day table: every row still there');
CALL tap.query_is('SELECT COUNT(*) FROM t.snap_m s LEFT JOIN t.m x ON x.id = s.id AND x.created_at = s.created_at AND x.v <=> s.v WHERE x.id IS NULL', '0', 'month table: every row still there');
CALL tap.partition_rows_is('t', 'd', 'pmax', 0, 'day table: the repair moved every row out of pmax');
CALL tap.partition_rows_is('t', 'm', 'pmax', 0, 'month table: the repair moved every row out of pmax');
CALL tap.partition_rows_is('t', 'd', 'p20261117', 1, 'day table: last second of the day is in its day');
CALL tap.partition_rows_is('t', 'd', 'p20270105', 1, 'day table: the row two months ahead has its partition');
CALL tap.has_partition('t', 'm', 'p202701', 'month table: partition of 2027-01');
CALL tap.has_partition('t', 'm', 'p202704', 'month table: partition of the row 5 months ahead');
CALL tap.partition_rows_is('t', 'm', 'p202612', 1, 'month table: 2026-12-31 23:59:59 stays in December');
CALL tap.partition_rows_is('t', 'm', 'p202701', 1, 'month table: 2027-01-01 00:00:00 is January (year boundary)');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''d'' AND action = ''check_pmax'' AND status = ''alert''', '1', 'day table: the rows in pmax were reported once');

-- a second run with nothing new: nothing moves
CALL tap.lives_ok('CALL partman.run_maintenance()', 'second maintenance');
CALL tap.query_is('SELECT COUNT(*) FROM t.d', '6', 'day table: count after the second run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error''', '0', 'still no error logged');

-- rows arrive in pmax between two runs and time moves on: they are repaired and nothing is lost
INSERT INTO t.d VALUES (7, '2027-03-01 00:00:00', 70), (8, '2027-03-01 00:00:01', 80);
CALL tap.set_now('2026-11-18 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance after new rows reached pmax');
CALL tap.partition_rows_is('t', 'd', 'pmax', 0, 'day table: pmax empty again');
CALL tap.query_is('SELECT CONCAT(COUNT(*), ''/'', COUNT(DISTINCT id), ''/'', SUM(id), ''/'', SUM(v)) FROM t.d', '8/8/36/360', 'day table: 8 rows, sums right');
CALL tap.partition_rows_is('t', 'd', 'p20270301', 2, 'day table: both late rows in their day');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error''', '0', 'no error after the third run');
CALL tap.query_is('SELECT COUNT(*) FROM t.m', '5', 'month table: count unchanged');

CALL tap.finish();
