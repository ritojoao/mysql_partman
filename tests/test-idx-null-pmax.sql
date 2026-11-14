-- NULL in the control column lands in the lowest partition (server behavior, MySQL 8.4 and MariaDB), which is why the
-- product refuses a nullable control column. A row in pmax is moved out of it by maintenance, so pmax stays empty.
-- Source: MySQL manual "Handling of NULL with RANGE partitioning". See tests/shell/test-idx-pruning.sh for the EXPLAIN side.
CALL tap.plan(13);
CALL tap.set_now('2026-11-14 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.n (id INT NOT NULL, d DATETIME NULL)
  PARTITION BY RANGE COLUMNS(d) (PARTITION p1 VALUES LESS THAN ('2026-01-01'), PARTITION p2 VALUES LESS THAN ('2027-01-01'), PARTITION pmax VALUES LESS THAN (MAXVALUE));
INSERT INTO t.n VALUES (1, NULL), (2, '2026-06-01'), (3, '2030-01-01');
CALL tap.query_is('SELECT COUNT(*) FROM t.n PARTITION (p1) WHERE d IS NULL', '1', 'DATETIME: NULL is stored in the lowest partition');
CALL tap.query_is('SELECT COUNT(*) FROM t.n PARTITION (p2)', '1', 'a dated row goes where its date says');
CALL tap.query_is('SELECT COUNT(*) FROM t.n PARTITION (pmax)', '1', 'a far row goes to pmax');
CALL tap.query_is('SELECT COUNT(*) FROM t.n WHERE d IS NULL', '1', 'IS NULL finds the row');

CREATE TABLE t.ni (id INT NULL, v INT)
  PARTITION BY RANGE COLUMNS(id) (PARTITION p1 VALUES LESS THAN (10), PARTITION p2 VALUES LESS THAN (20), PARTITION pmax VALUES LESS THAN (MAXVALUE));
INSERT INTO t.ni VALUES (NULL, 1), (15, 2);
CALL tap.query_is('SELECT COUNT(*) FROM t.ni PARTITION (p1) WHERE id IS NULL', '1', 'INT: NULL is stored in the lowest partition');

-- the product refuses to manage it: retention would drop the NULL rows with the oldest partition
CALL tap.throws_ok('CALL partman.create_parent(''t.n'', ''d'', ''time'', ''1 day'', 3)', '^partman: .*must be NOT NULL', 'create_parent: nullable control column refused with "partman: "');

-- pmax: a managed table with a row in pmax; maintenance moves it out and leaves pmax empty
CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
INSERT INTO t.events (created_at) VALUES ('2026-11-14 10:00:00'), ('2026-11-20 10:00:00'), ('2026-11-21 10:00:00');
CALL tap.partition_rows_is('t', 'events', 'pmax', 2, 'two rows are in pmax');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance');
CALL tap.partition_rows_is('t', 'events', 'pmax', 0, 'pmax is empty again');
CALL tap.partition_rows_is('t', 'events', 'p20261120', 1, 'the first row sits in its own day');
CALL tap.partition_rows_is('t', 'events', 'p20261121', 1, 'the second too');
CALL tap.log_count_is('t.events', 'check_pmax', 'alert', 1, 'rows in pmax are reported as an alert');
CALL tap.query_is('SELECT COUNT(*) FROM t.events', '3', 'no row lost');

CALL tap.finish();
