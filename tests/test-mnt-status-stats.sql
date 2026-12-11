-- partman.status on a table with many partitions. MySQL 8 computes the InnoDB statistics of every partition whose
-- TABLE_ROWS it reads (one table open per partition), so a view that sums TABLE_ROWS over all of them costs time that
-- grows with the partition count even though a time table only reports the rows of pmax. The view reads TABLE_ROWS for
-- pmax only on a time table; an id table needs the rows of every partition (premade counts the partitions after the last
-- one that holds rows). MariaDB computes no per partition statistics: the counter assertion is reported as skipped there.
CALL tap.plan(7);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.big (id BIGINT NOT NULL AUTO_INCREMENT, c DATETIME NOT NULL, PRIMARY KEY (id, c));
CALL partman.create_partition('t.big', 'c', '1 day', '{"start_partition": "2026-01-01", "premake": 3}');
INSERT INTO t.big (c) VALUES ('2026-11-10 01:00:00'), ('2026-11-10 02:00:00'), ('2026-11-20 01:00:00'), ('2026-11-21 01:00:00'), ('2026-11-22 01:00:00');
CREATE TABLE t.byid (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, v INT NOT NULL);
CALL partman.create_partition('t.byid', 'id', '1000', '{"premake": 4}');
INSERT INTO t.byid (v) SELECT n FROM (SELECT 1 n UNION SELECT 2 UNION SELECT 3) AS s;
ANALYZE TABLE t.big, t.byid;
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''big'' AND PARTITION_NAME IS NOT NULL', '318', 'setup: 317 daily partitions and pmax');
CALL tap.query_is('SELECT COUNT(*) FROM t.big PARTITION (pmax)', '3', 'setup: three rows in pmax');

-- the answers
CALL tap.query_is('SELECT CONCAT_WS(''|'', `partitions`, premade, pmax_rows_estimate, oldest_partition, newest_partition, partitions_left) FROM partman.status WHERE table_name = ''big''', '318|3|3|p20260101|p20261113|7874', 'time table: partitions, premade, rows in pmax, oldest, newest, partitions left');
CALL tap.query_is('SELECT CONCAT_WS(''|'', `partitions`, premade, pmax_rows_estimate) FROM partman.status WHERE table_name = ''byid''', '6|4|0', 'id table: partitions, premade (after the last partition with rows) and rows in pmax');
INSERT INTO t.byid (id, v) VALUES (2500, 1);
ANALYZE TABLE t.byid;
CALL tap.query_is('SELECT premade FROM partman.status WHERE table_name = ''byid''', '2', 'id table: premade counts from the last partition that holds rows (p2000 here)');

-- the cost: table opens during one read of the view on the time table (one per partition when TABLE_ROWS is read for all)
CALL tap.exec_mysql('SET @hits0 = (SELECT VARIABLE_VALUE FROM performance_schema.session_status WHERE VARIABLE_NAME = ''Table_open_cache_hits'')');
SELECT COUNT(*) INTO @n FROM partman.status WHERE table_name = 'big';
CALL tap.exec_mysql('SET @hits1 = (SELECT VARIABLE_VALUE FROM performance_schema.session_status WHERE VARIABLE_NAME = ''Table_open_cache_hits'')');
CALL tap.skip_mariadb(1, 'no per partition statistics, the counter does not move');
CALL tap.query_is('SELECT IF(@hits1 - @hits0 < 50, ''few'', CONCAT(@hits1 - @hits0, '' table opens''))', 'few', 'status on a time table: no table open per partition (TABLE_ROWS read for pmax only)');
CALL tap.query_is('SELECT @n', '1', 'status: one row for the time table');
CALL tap.finish();
