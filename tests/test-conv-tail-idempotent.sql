-- Huge-table conversion: the tail copy (the rows written to ev_old after the last partition_data_proc batch). Run
-- twice it must not duplicate rows or leave a half-copied state. Three ways to write it, and what each does the
-- second time: a watermark recomputed from the new table, INSERT IGNORE with a fixed watermark, and a plain INSERT
-- with a fixed watermark (refused with 1062, the statement rolled back, the table unchanged).
-- Plan: 17 assertions.
CALL tap.plan(17);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.digits (d INT NOT NULL PRIMARY KEY);
INSERT INTO t.digits VALUES (0), (1), (2), (3), (4), (5), (6), (7), (8), (9);
CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id), KEY ix_v (v));
INSERT INTO t.ev (created_at, v)
  SELECT TIMESTAMP('2026-11-01 00:00:00') + INTERVAL (n DIV 30) DAY + INTERVAL (n MOD 30) HOUR, n
    FROM (SELECT a.d + 10 * b.d + 100 * c.d AS n FROM t.digits a, t.digits b, t.digits c WHERE c.d < 3) x ORDER BY n;
CREATE TABLE t.ev_new LIKE t.ev;
ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.ev_new', 'created_at', '1 day', '{"start_partition": "2026-11-01", "premake": 4}');
CALL partman.partition_data_proc('t.ev_new', 't.ev', '{"batch_size": 100}');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '300', 'setup: 300 rows copied');

-- 60 rows arrive in the old table after the copy, then the swap
INSERT INTO t.ev (created_at, v)
  SELECT '2026-11-10 06:00:00' + INTERVAL n MINUTE, 1000 + n FROM (SELECT a.d + 10 * b.d AS n FROM t.digits a, t.digits b) x WHERE n < 60;
SET @wm = (SELECT MAX(id) FROM t.ev_new);
RENAME TABLE t.ev TO t.ev_old, t.ev_new TO t.ev;
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '300', 'after the swap: the copied rows only');

-- 1. watermark recomputed from the new table: the second run copies nothing
SET @sql_tail = 'INSERT INTO t.ev SELECT * FROM t.ev_old WHERE id > (SELECT COALESCE(MAX(id), 0) FROM t.ev)';
CALL tap.lives_ok(@sql_tail, 'tail, first run');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '360', 'first run: 60 rows carried over');
CALL tap.lives_ok(@sql_tail, 'tail, second run: no error');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '360', 'second run: nothing duplicated');
CALL tap.query_is('SELECT COUNT(*) - COUNT(DISTINCT id) FROM t.ev', '0', 'every id once');

-- 2. INSERT IGNORE with the fixed watermark: the second run skips every row
CALL tap.lives_ok('INSERT IGNORE INTO t.ev SELECT * FROM t.ev_old WHERE id > @wm', 'INSERT IGNORE tail over rows already there');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '360', 'INSERT IGNORE: nothing duplicated');

-- 3. plain INSERT with the fixed watermark: the second run fails whole
CALL tap.throws_ok('INSERT INTO t.ev SELECT * FROM t.ev_old WHERE id > @wm', '1062|[Dd]uplicate entry', 'fixed watermark, plain INSERT: duplicate key');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '360', 'the refused statement left the table as it was');

-- a tail interrupted halfway (only the first 25 rows) and finished by the recomputed watermark: exact count
CREATE TABLE t.ev2 LIKE t.ev_old;
CREATE TABLE t.ev2_new LIKE t.ev_old;
ALTER TABLE t.ev2_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.ev2_new', 'created_at', '1 day', '{"start_partition": "2026-11-01", "premake": 4}');
INSERT INTO t.ev2 SELECT * FROM t.ev_old;
CALL partman.partition_data_proc('t.ev2_new', 't.ev2', '{"batch_size": 100}');
INSERT INTO t.ev2 (created_at, v) VALUES ('2026-11-10 20:00:00', 7), ('2026-11-10 20:01:00', 8), ('2026-11-10 20:02:00', 9);
RENAME TABLE t.ev2 TO t.ev2_old, t.ev2_new TO t.ev2;
INSERT INTO t.ev2 SELECT * FROM t.ev2_old WHERE id > (SELECT MAX(id) FROM t.ev2) LIMIT 2;
CALL tap.query_is('SELECT COUNT(*) FROM t.ev2', '362', 'interrupted tail: two of three rows carried');
INSERT INTO t.ev2 SELECT * FROM t.ev2_old WHERE id > (SELECT MAX(id) FROM t.ev2);
CALL tap.query_is('SELECT COUNT(*) FROM t.ev2', '363', 'the repeated tail adds the missing row');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev2 o WHERE NOT EXISTS (SELECT 1 FROM t.ev2_old p WHERE p.id = o.id AND p.created_at = o.created_at AND p.v = o.v)', '0', 'ev2 has no row that ev2_old lacks');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev2_old o WHERE NOT EXISTS (SELECT 1 FROM t.ev2 p WHERE p.id = o.id AND p.created_at = o.created_at AND p.v = o.v)', '0', 'ev2 has every row of ev2_old');

-- the checksum of the first table still matches
CALL tap.query_is('SELECT (SELECT SUM(CRC32(CONCAT_WS(''|'', id, created_at, v))) FROM t.ev) = (SELECT SUM(CRC32(CONCAT_WS(''|'', id, created_at, v))) FROM t.ev_old)', '1',
                  'ev and ev_old have the same checksum after all the runs');
CALL tap.partition_rows_is('t', 'ev', 'pmax', 0, 'nothing in pmax');

CALL tap.finish();
