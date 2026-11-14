-- Pins that partition_data_proc is idempotent after a finished run (no duplicate key error, only new rows copied, no stuck marker)
-- Source: docs/migrate_to_partman.md section B ("a finished partition_data_proc starts again from the first row of the
-- source, and rows that are already in the new table fail with a duplicate key"), docs/mysql_partman_howto.md; the
-- guide works around it with a plain INSERT ... SELECT for the tail.
-- A DBA expects the call to be idempotent: after "done", a second call
-- copies nothing (or only rows that are not there yet, e.g. new ones past the last key) and does not raise.
-- Before 1.1.0 the second call raised: partman: batch failed, rolled back: errno 1062 (the table keeps its rows), and the unfinished
-- marker partition_data_in_progress stays 1, so scheduled maintenance skips the new table until a copy finishes.
-- Run by hand: mysql ... < tests/pending/test-conv-rerun-after-done.sql (not part of tests/run.sh).
CALL tap.plan(8);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.digits (d INT NOT NULL PRIMARY KEY);
INSERT INTO t.digits VALUES (0), (1), (2), (3), (4), (5), (6), (7), (8), (9);
CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id));
INSERT INTO t.ev (created_at, v)
  SELECT TIMESTAMP('2026-11-01 00:00:00') + INTERVAL (n DIV 30) DAY + INTERVAL (n MOD 30) HOUR, n
    FROM (SELECT a.d + 10 * b.d + 100 * c.d AS n FROM t.digits a, t.digits b, t.digits c WHERE c.d < 3) x ORDER BY n;
CREATE TABLE t.ev_new LIKE t.ev;
ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.ev_new', 'created_at', '1 day', '{"start_partition": "2026-11-01", "premake": 4}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.ev_new'', ''t.ev'', ''{"batch_size": 100}'')', 'first run');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '300', 'all rows copied');

-- the second call over a finished copy
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.ev_new'', ''t.ev'', ''{"batch_size": 100}'')', 'second run over a finished copy does not raise');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '300', 'and copies nothing twice');

-- rows that arrived in the source meanwhile are carried by the next call, past the last key
INSERT INTO t.ev (created_at, v) VALUES ('2026-11-10 06:00:00', 1001), ('2026-11-10 07:00:00', 1002);
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.ev_new'', ''t.ev'', ''{"batch_size": 100}'')', 'third run, after two new rows in the source');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '302', 'the two new rows were carried over');
CALL tap.query_is('SELECT COUNT(*) - COUNT(DISTINCT id) FROM t.ev_new', '0', 'no duplicate');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''ev_new''', '0', 'no unfinished marker');

CALL tap.finish();
