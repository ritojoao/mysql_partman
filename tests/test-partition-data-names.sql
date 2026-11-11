-- partition_data_proc with "method": "stage": the position and the staging table belong to one table. Two tables
-- with the same name in two schemas drain side by side, a table name with a dot is staged and resumed, and a
-- table name of 64 characters gets a staging table name of 64 characters. Ordinary names keep <table>_pmax_stage.
CALL tap.plan(30);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- the same table name in two schemas: both runs stop after one batch, so both staging tables exist together
CREATE TABLE t.w (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CREATE TABLE t_archive.w (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.w', 'created_at', '1 day', '{"premake": 1}');
CALL partman.create_partition('t_archive.w', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.w SELECT n, TIMESTAMP('2026-11-19 06:00:00') + INTERVAL n DAY FROM (SELECT 1 n UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6) x;
INSERT INTO t_archive.w SELECT n, TIMESTAMP('2026-11-19 06:00:00') + INTERVAL n DAY FROM (SELECT 1 n UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6) x;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.w'', NULL, ''{"method": "stage", "batch_size": 2, "batches": 1}'')', 'schema t: stop after one batch');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t_archive.w'', NULL, ''{"method": "stage", "batch_size": 2, "batches": 1}'')', 'schema t_archive: stop after one batch');
CALL tap.has_table('t', 'w_pmax_stage', 'schema t: staging table');
CALL tap.has_table('t_archive', 'w_pmax_stage', 'schema t_archive: staging table');
CALL tap.query_is('SELECT COUNT(*) FROM t.w_pmax_stage', '2', 'schema t: two rows staged');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.w_pmax_stage', '2', 'schema t_archive: two rows staged');
CALL tap.query_is('SELECT GROUP_CONCAT(JSON_UNQUOTE(JSON_EXTRACT(partition_data_position, ''$.stage'')) ORDER BY table_schema) FROM partman.part_config',
                  't.w_pmax_stage,t_archive.w_pmax_stage', 'each position names the staging table of its own schema');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.w'', NULL, ''{"method": "stage", "batch_size": 2}'')', 'schema t: resume to the end');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.w_pmax_stage', '2', 'schema t_archive: its staging table is untouched');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t_archive.w'', NULL, ''{"method": "stage", "batch_size": 2}'')', 'schema t_archive: resume to the end');
CALL tap.query_is('SELECT COUNT(*) FROM t.w', '6', 'schema t: no row lost');
CALL tap.query_is('SELECT COUNT(*) FROM t_archive.w', '6', 'schema t_archive: no row lost');
CALL tap.partition_rows_is('t', 'w', 'pmax', 0, 'schema t: pmax empty');
CALL tap.partition_rows_is('t_archive', 'w', 'pmax', 0, 'schema t_archive: pmax empty');
CALL tap.hasnt_table('t', 'w_pmax_stage', 'schema t: staging table dropped');
CALL tap.hasnt_table('t_archive', 'w_pmax_stage', 'schema t_archive: staging table dropped');

-- a table name with a dot
CREATE TABLE t.`a.b` (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('`t`.`a.b`', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.`a.b` SELECT n, TIMESTAMP('2026-11-19 06:00:00') + INTERVAL n DAY FROM (SELECT 1 n UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6) x;
CALL tap.lives_ok('CALL partman.partition_data_proc(''`t`.`a.b`'', NULL, ''{"method": "stage", "batch_size": 2, "batches": 1}'')', 'dot: stop after one batch');
CALL tap.has_table('t', 'a.b_pmax_stage', 'dot: staging table');
CALL tap.query_is('SELECT JSON_UNQUOTE(JSON_EXTRACT(partition_data_position, ''$.stage'')) FROM partman.part_config WHERE table_name = ''a.b''', 't.a.b_pmax_stage', 'dot: position names the staging table');
CALL tap.lives_ok('CALL partman.partition_data_proc(''`t`.`a.b`'', NULL, ''{"method": "stage", "batch_size": 2}'')', 'dot: resume to the end');
CALL tap.query_is('SELECT COUNT(*) FROM t.`a.b`', '6', 'dot: no row lost');
CALL tap.hasnt_table('t', 'a.b_pmax_stage', 'dot: staging table dropped');

-- a table name of 64 characters: the staging table name is cut to stay within 64
CREATE TABLE t.`nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn` (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.`nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn` SELECT n, TIMESTAMP('2026-11-19 06:00:00') + INTERVAL n DAY FROM (SELECT 1 n UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6) x;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn'', NULL, ''{"method": "stage", "batch_size": 2, "batches": 1}'')', 'long: stop after one batch');
CALL tap.has_table('t', 'nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn_pmax_stage', 'long: staging table of 64 characters');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn'', NULL, ''{"method": "stage", "batch_size": 2}'')', 'long: resume to the end');
CALL tap.query_is('SELECT COUNT(*) FROM t.`nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn`', '6', 'long: no row lost');
CALL tap.hasnt_table('t', 'nnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnnn_pmax_stage', 'long: staging table dropped');

-- ordinary names: <table>_pmax_stage, as before
CREATE TABLE t.o (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.o', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.o SELECT n, TIMESTAMP('2026-11-19 06:00:00') + INTERVAL n DAY FROM (SELECT 1 n UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6) x;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.o'', NULL, ''{"method": "stage", "batch_size": 2}'')', 'ordinary: stage drain');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''o'' AND action = ''partition_data'' AND message = ''done: pmax is empty, 6 rows moved through t.o_pmax_stage''', '1', 'ordinary: staging table name in the log');
CALL tap.hasnt_table('t', 'o_pmax_stage', 'ordinary: staging table dropped');

CALL tap.finish();
