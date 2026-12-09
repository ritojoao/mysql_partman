-- Drain of pmax for a month and a day interval, across month, year and short-month boundaries, and for rows with a
-- NULL control value (MySQL stores NULL in the lowest partition, never in pmax, so the drain does not touch it).
CALL tap.plan(25);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.m (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.m', 'created_at', '1 month', '{"premake": 1}');
INSERT INTO t.m VALUES (1, '2026-12-31 23:59:59'), (2, '2027-01-01 00:00:00'), (3, '2027-01-31 23:59:59'), (4, '2027-02-01 00:00:00'),
                       (5, '2027-02-28 23:59:59'), (6, '2027-03-01 00:00:00'), (7, '2027-03-01 00:00:01'), (8, '2027-06-15 12:00:00');
CALL tap.partition_rows_is('t', 'm', 'pmax', 7, 'month: the rows beyond the premake start in pmax');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.m'', NULL, ''{"batch_size": 3}'')', 'month: drain with batch_size 3');
CALL tap.partition_rows_is('t', 'm', 'pmax', 0, 'month: pmax empty');
CALL tap.query_is('SELECT CONCAT(COUNT(*), ''/'', COUNT(DISTINCT id), ''/'', SUM(id)) FROM t.m', '8/8/36', 'month: no row lost or duplicated');
CALL tap.partition_rows_is('t', 'm', 'p202612', 1, 'month: 31 Dec 23:59:59 is December');
CALL tap.partition_rows_is('t', 'm', 'p202701', 2, 'month: 1 Jan 00:00:00 and 31 Jan 23:59:59 are January');
CALL tap.partition_rows_is('t', 'm', 'p202702', 2, 'month: 1 Feb and 28 Feb 23:59:59 are February');
CALL tap.partition_rows_is('t', 'm', 'p202703', 2, 'month: both rows of 1 March are March');
CALL tap.has_partition('t', 'm', 'p202706', 'month: partition of the last row');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''m'' AND status = ''error''', '0', 'month: no error logged');

CREATE TABLE t.d (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.d', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.d VALUES (1, '2026-12-31 23:59:59'), (2, '2027-01-01 00:00:00'), (3, '2027-02-28 23:59:59'), (4, '2027-03-01 00:00:00'), (5, '2027-03-01 12:00:00');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d'', NULL, ''{"batch_size": 2}'')', 'day: drain with batch_size 2');
CALL tap.partition_rows_is('t', 'd', 'pmax', 0, 'day: pmax empty');
CALL tap.partition_rows_is('t', 'd', 'p20261231', 1, 'day: last second of the year');
CALL tap.partition_rows_is('t', 'd', 'p20270101', 1, 'day: first second of the year');
CALL tap.partition_rows_is('t', 'd', 'p20270228', 1, 'day: 28 Feb (short month)');
CALL tap.partition_rows_is('t', 'd', 'p20270301', 2, 'day: 1 March');
CALL tap.query_is('SELECT COUNT(*) FROM t.d', '5', 'day: no row lost');

-- NULL control value: a nullable control column is refused at create time
CREATE TABLE t.nn (id BIGINT NOT NULL, created_at DATETIME NULL, PRIMARY KEY (id));
CALL tap.throws_ok('CALL partman.create_partition(''t.nn'', ''created_at'', ''1 day'', ''{"premake": 1}'')', '^partman: created_at is nullable; the control column must be NOT NULL', 'null: nullable control column refused at create');
-- ... but a DBA can loosen it later: NULL goes to the lowest partition (MySQL rule), never to pmax, and the drain leaves it there
CREATE TABLE t.n (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.n', 'created_at', '1 day', '{"premake": 1}');
ALTER TABLE t.n DROP PRIMARY KEY, ADD UNIQUE KEY uk (id, created_at), MODIFY created_at DATETIME NULL;
INSERT INTO t.n VALUES (1, NULL), (2, NULL), (3, '2026-12-05 10:00:00'), (4, '2026-12-06 10:00:00');
CALL tap.query_is('SELECT COUNT(*) FROM t.n PARTITION (pmax)', '2', 'null: only the dated rows wait in pmax');
CALL tap.query_is('SELECT COUNT(*) FROM t.n PARTITION (p20261110)', '2', 'null: NULL rows sit in the lowest partition');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n'', NULL, ''{"batch_size": 1}'')', 'null: drain runs');
CALL tap.partition_rows_is('t', 'n', 'pmax', 0, 'null: pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.n', '4', 'null: no row lost');
CALL tap.query_is('SELECT COUNT(*) FROM t.n PARTITION (p20261110) WHERE created_at IS NULL', '2', 'null: both NULL rows stayed in the lowest partition');
CALL tap.query_is('SELECT COUNT(*) FROM t.n PARTITION (p20261205, p20261206) WHERE created_at IS NOT NULL', '2', 'null: dated rows in their days');

CALL tap.finish();
