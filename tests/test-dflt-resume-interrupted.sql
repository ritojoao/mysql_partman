-- A pmax drain that stops half way (option batches, or a position left behind by a dead session) resumes where it
-- stopped: rows that reached pmax meanwhile are drained too, a drain with the other method is refused until the
-- run ends, and the final content is the starting content plus the late rows, each row once.
CALL tap.plan(27);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.nums (n INT NOT NULL PRIMARY KEY);
INSERT INTO t.nums SELECT a.N + b.N * 10 + c.N * 100 + 1
  FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a,
       (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) b,
       (SELECT 0 N UNION SELECT 1 UNION SELECT 2) c
  WHERE a.N + b.N * 10 + c.N * 100 + 1 <= 240;

CREATE TABLE t.r (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.c (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t.s (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.r', 'created_at', '1 day', '{"premake": 1}');
CALL partman.create_partition('t.c', 'created_at', '1 day', '{"premake": 1}');
CALL partman.create_partition('t.s', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.r SELECT n, TIMESTAMP('2026-12-01 00:00:00') + INTERVAL (n % 6) DAY + INTERVAL n MINUTE, n * 3 FROM t.nums;
INSERT INTO t.c SELECT * FROM t.r;
INSERT INTO t.s SELECT * FROM t.r;

-- 1. stop after two slices
CALL partman.partition_data_proc('t.r', NULL, '{"batch_size": 7, "batches": 2}');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''r''', '1', 'r: marker set after the stop');
CALL tap.query_is('SELECT JSON_EXTRACT(partition_data_position, ''$.slices'') FROM partman.part_config WHERE table_name = ''r''', '2', 'r: position counts the 2 slices');
CALL tap.partition_rows_is('t', 'r', 'pmax', 160, 'r: two days (80 rows) left pmax');
CALL tap.query_is('SELECT COUNT(*) FROM t.r', '240', 'r: nothing lost at the stop');
-- rows reach pmax while the run is stopped
INSERT INTO t.r VALUES (1001, '2026-12-10 10:00:00', 1), (1002, '2026-12-10 11:00:00', 2), (1003, '2026-12-03 09:00:00', 3);
CALL tap.query_is('SELECT COUNT(*) FROM t.r PARTITION (pmax)', '163', 'r: the 3 late rows landed in pmax');
CALL partman.partition_data_proc('t.r', NULL, '{"batch_size": 7}');
CALL tap.partition_rows_is('t', 'r', 'pmax', 0, 'r: the resume drained everything, late rows too');
CALL tap.query_is('SELECT CONCAT(COUNT(*), ''/'', COUNT(DISTINCT id), ''/'', SUM(id), ''/'', SUM(v)) FROM t.r', '243/243/31926/86766', 'r: 240 rows plus 3 late rows, each once');
CALL tap.partition_rows_is('t', 'r', 'p20261210', 2, 'r: late rows in their day');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''r''', '0', 'r: marker cleared');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''r'' AND message LIKE ''resumed%''', '1', 'r: the resume is logged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''r'' AND status = ''error''', '0', 'r: no error logged');

-- 2. a position left by a session that died: marker and position set by hand, the run picks it up
UPDATE partman.part_config SET partition_data_in_progress = 1, partition_data_position = JSON_OBJECT('mode', 'pmax', 'slices', 5)
 WHERE table_name = 'c';
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.c'', NULL, ''{"batch_size": 7}'')', 'c: run over a position left behind');
CALL tap.partition_rows_is('t', 'c', 'pmax', 0, 'c: pmax drained');
CALL tap.query_is('SELECT CONCAT(COUNT(*), ''/'', COUNT(DISTINCT id), ''/'', SUM(id), ''/'', SUM(v)) FROM t.c', '240/240/28920/86760', 'c: no row lost or duplicated');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''c''', '0', 'c: marker cleared');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''c'' AND message LIKE ''resumed%''', '1', 'c: logged as a resume');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''c'' AND status = ''error''', '0', 'c: no error logged');

-- 3. stage method stopped in the middle, then resumed
CALL partman.partition_data_proc('t.s', NULL, '{"method": "stage", "batch_size": 7, "batches": 3}');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''s''', '1', 's: marker set after the stop');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''s_pmax_stage''', '1', 's: staging table kept for the resume');
CALL tap.query_is('SELECT (SELECT COUNT(*) FROM t.s) + (SELECT COUNT(*) FROM t.s_pmax_stage)', '240', 's: rows in the table plus the stage equal the start');
CALL tap.query_is('SELECT (SELECT COUNT(*) FROM t.s_pmax_stage) BETWEEN 1 AND 239', '1', 's: rows are parked in the stage');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.s'', NULL, ''{"batch_size": 7}'')', '^partman: an unfinished', 's: the other method is refused meanwhile');
CALL tap.query_is('SELECT (SELECT COUNT(*) FROM t.s) + (SELECT COUNT(*) FROM t.s_pmax_stage)', '240', 's: the refusal changed nothing');
CALL partman.partition_data_proc('t.s', NULL, '{"method": "stage", "batch_size": 7}');
CALL tap.partition_rows_is('t', 's', 'pmax', 0, 's: the resume emptied pmax');
CALL tap.query_is('SELECT CONCAT(COUNT(*), ''/'', COUNT(DISTINCT id), ''/'', SUM(id), ''/'', SUM(v)) FROM t.s', '240/240/28920/86760', 's: no row lost or duplicated');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''s_pmax_stage''', '0', 's: staging table dropped at the end');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''s'' AND status = ''error''', '0', 's: no error logged');

CALL tap.finish();
