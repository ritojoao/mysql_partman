-- A DBA changed the partitions by hand with REORGANIZE. A partition wider than the interval is split back by
-- partition_gap_fill (dry run first, then for real, second run is a no-op) with every row kept in its day. A
-- partition whose name does not match its bound is judged by the bound: gap fill plans nothing, maintenance does
-- not fail or create a duplicate, rows stay. check_default only looks at pmax and stays quiet for both.
CALL tap.plan(23);
CALL tap.set_now('2026-12-02 12:00:00');
SET @partman_quiet = 1;

-- wider partition: 3 days (12-03..12-05) merged into one named after the last day
CREATE TABLE t.w (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.w', 'created_at', '1 day', '{"premake": 5, "start_partition": "2026-12-01"}');
INSERT INTO t.w VALUES (1, '2026-12-01 10:00:00'), (2, '2026-12-03 10:00:00'), (3, '2026-12-04 10:00:00'), (4, '2026-12-05 10:00:00'), (5, '2026-12-05 23:59:59');
ALTER TABLE t.w REORGANIZE PARTITION p20261203, p20261204, p20261205 INTO (PARTITION p20261205 VALUES LESS THAN ('2026-12-06'));
CALL tap.partitions_are('t', 'w', 'p20261201,p20261202,p20261205,p20261206,p20261207,pmax', 'wide: three days are one partition');
CALL tap.partition_rows_is('t', 'w', 'p20261205', 4, 'wide: its rows are together');

CALL partman.partition_gap_fill('t.w', 1);
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '1', 'wide: dry run plans one statement');
CALL tap.query_is('SELECT statement LIKE ''ALTER TABLE `t`.`w` REORGANIZE PARTITION `p20261205` INTO (PARTITION `p20261203` VALUES LESS THAN (''''2026-12-04 00:00:00''''), PARTITION `p20261204` VALUES LESS THAN (''''2026-12-05 00:00:00''''), PARTITION `p20261205` VALUES LESS THAN (''''2026-12-06 00:00:00''''))'' FROM partman.partman_result', '1', 'wide: the plan splits it at the day bounds');
CALL tap.partitions_are('t', 'w', 'p20261201,p20261202,p20261205,p20261206,p20261207,pmax', 'wide: the dry run changed nothing');
CALL partman.check_default(1);
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'wide: check_default has nothing to say, pmax is empty');

CALL partman.partition_gap_fill('t.w', 0);
CALL tap.partitions_are('t', 'w', 'p20261201,p20261202,p20261203,p20261204,p20261205,p20261206,p20261207,pmax', 'wide: split back into days');
CALL tap.partition_rows_is('t', 'w', 'p20261203', 1, 'wide: 12-03 row in its day');
CALL tap.partition_rows_is('t', 'w', 'p20261204', 1, 'wide: 12-04 row in its day');
CALL tap.partition_rows_is('t', 'w', 'p20261205', 2, 'wide: both 12-05 rows in their day');
CALL tap.query_is('SELECT CONCAT(COUNT(*), ''/'', COUNT(DISTINCT id), ''/'', SUM(id)) FROM t.w', '5/5/15', 'wide: no row lost or duplicated');
CALL partman.partition_gap_fill('t.w', 0);
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'wide: second run, nothing to split');

-- name that does not match the bound: p20261299 holds the range of 12-04
CREATE TABLE t.x (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.x', 'created_at', '1 day', '{"premake": 5, "start_partition": "2026-12-01"}');
INSERT INTO t.x VALUES (1, '2026-12-03 10:00:00'), (2, '2026-12-04 10:00:00'), (3, '2026-12-05 10:00:00');
ALTER TABLE t.x REORGANIZE PARTITION p20261204 INTO (PARTITION p20261299 VALUES LESS THAN ('2026-12-05'));
CALL tap.partitions_are('t', 'x', 'p20261201,p20261202,p20261203,p20261299,p20261205,p20261206,p20261207,pmax', 'misnamed: one partition has a name that does not match');
CALL partman.partition_gap_fill('t.x', 1);
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'misnamed: the bounds are contiguous, gap fill plans nothing');
CALL partman.check_default(1);
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'misnamed: check_default looks only at pmax and stays quiet');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'misnamed: maintenance runs');
CALL tap.partitions_are('t', 'x', 'p20261201,p20261202,p20261203,p20261299,p20261205,p20261206,p20261207,pmax', 'misnamed: no duplicate partition made, name kept');
CALL tap.partition_rows_is('t', 'x', 'p20261299', 1, 'misnamed: row stays where its bound puts it');
CALL tap.query_is('SELECT COUNT(*) FROM t.x', '3', 'misnamed: no row lost');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name IN (''w'', ''x'') AND status = ''error''', '0', 'no error logged');

-- time moves on: maintenance keeps adding days after the odd partition
CALL tap.set_now('2026-12-05 12:00:00');
CALL partman.run_maintenance();
CALL tap.has_partition('t', 'x', 'p20261210', 'misnamed: premake goes on past it');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name IN (''w'', ''x'') AND status = ''error''', '0', 'still no error logged');
CALL tap.query_is('SELECT COUNT(*) FROM t.x', '3', 'misnamed: rows intact after the later run');

CALL tap.finish();
