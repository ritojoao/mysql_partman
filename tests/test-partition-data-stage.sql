-- partition_data_proc with "method": "stage": the rows of pmax move in batches with row locks only, through a
-- staging table (phase out), and are copied back after their partitions exist (phase in). Time and id
-- partitions, a composite primary key, a stop by batches in each phase and the resume, a failed batch, a custom
-- staging table, triggers, and the refusals. The default method keeps its REORGANIZE slices.
CALL tap.plan(81);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- 30 rows, one per day from 2026-11-20: all of them wait in pmax
CREATE TABLE t.p (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.p', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.p SELECT n, TIMESTAMP('2026-11-19 06:00:00') + INTERVAL n DAY, n
  FROM (SELECT a.N + b.N * 10 + 1 AS n FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a,
                                          (SELECT 0 N UNION SELECT 1 UNION SELECT 2) b) x;
CALL tap.partition_rows_is('t', 'p', 'pmax', 30, 'all rows start in pmax');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.p'', NULL, ''{"method": "stage", "batch_size": 10}'')', 'stage drain in batches of 10');
CALL tap.partition_rows_is('t', 'p', 'pmax', 0, 'pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.p', '30', 'no row lost');
CALL tap.query_is('SELECT SUM(v) FROM t.p', '465', 'values intact');
CALL tap.has_partition('t', 'p', 'p20261219', 'partition of the last row');
CALL tap.partition_rows_is('t', 'p', 'p20261120', 1, 'first row in its day');
CALL tap.hasnt_table('t', 'p_pmax_stage', 'staging table dropped');
CALL tap.query_is('SELECT CONCAT(partition_data_in_progress, ''/'', partition_data_position IS NULL) FROM partman.part_config WHERE table_name = ''p''', '0/1', 'marker and position cleared');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''p'' AND action = ''partition_data'' AND message = ''started: drain pmax through t.p_pmax_stage''', '1', 'start logged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''p'' AND action = ''partition_data'' AND message LIKE ''batch % rows staged%''', '3', 'three batches staged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''p'' AND action = ''partition_data'' AND message LIKE ''batch % rows copied back%''', '3', 'three batches copied back');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''p'' AND action = ''partition_data'' AND message = ''done: pmax is empty, 30 rows moved through t.p_pmax_stage''', '1', 'done logged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''p'' AND action = ''partition_data'' AND message LIKE ''slice %''', '0', 'no REORGANIZE slice');

-- id partitions
CREATE TABLE t.i (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.i', 'id', '100', '{"premake": 1}');
INSERT INTO t.i SELECT n * 10, n FROM (SELECT a.N + b.N * 10 + 1 AS n FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a, (SELECT 0 N UNION SELECT 1 UNION SELECT 2) b) x;
CALL tap.query_is('SELECT (SELECT COUNT(*) FROM t.i PARTITION (pmax)) > 0', '1', 'id: rows wait in pmax');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.i'', NULL, ''{"method": "stage", "batch_size": 7}'')', 'id partitions');
CALL tap.partition_rows_is('t', 'i', 'pmax', 0, 'id: pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.i', '30', 'id: no row lost');
CALL tap.hasnt_table('t', 'i_pmax_stage', 'id: staging table dropped');

-- stop by batches in phase out, then in phase in, then resume to the end
CREATE TABLE t.r (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.r', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.r SELECT id, created_at, v FROM t.p WHERE id <= 12;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.r'', NULL, ''{"method": "stage", "batch_size": 4, "batches": 1}'')', 'stop after one batch of phase out');
CALL tap.query_is('SELECT CONCAT(partition_data_in_progress, '' '', JSON_UNQUOTE(JSON_EXTRACT(partition_data_position, ''$.phase'')), '' '', JSON_EXTRACT(partition_data_position, ''$.rows'')) FROM partman.part_config WHERE table_name = ''r''',
                  '1 out 4', 'marker set, phase out, 4 rows staged');
CALL tap.query_is('SELECT COUNT(*) FROM t.r_pmax_stage', '4', 'four rows in the staging table');
CALL tap.query_is('SELECT COUNT(*) FROM t.r', '8', 'eight rows left in the table');
CALL tap.query_is('SELECT CONCAT(JSON_UNQUOTE(JSON_EXTRACT(partition_data_position, ''$.method'')), ''/'', JSON_UNQUOTE(JSON_EXTRACT(partition_data_position, ''$.stage''))) FROM partman.part_config WHERE table_name = ''r''',
                  'stage/t.r_pmax_stage', 'position: method and staging table');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.r'', NULL, ''{"batch_size": 4}'')',
                   '^partman: an unfinished stage drain exists; run it again with option method stage', 'the other method is refused');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.r'', NULL, ''{"method": "stage", "stage_table": "other_stage"}'')',
                   '^partman: an unfinished drain stages into t.r_pmax_stage', 'another staging table is refused');
-- two more batches finish phase out; the run stops at the first batch of phase in
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.r'', NULL, ''{"method": "stage", "batch_size": 4, "batches": 2}'')', 'resume: end of phase out');
CALL tap.query_is('SELECT CONCAT(JSON_UNQUOTE(JSON_EXTRACT(partition_data_position, ''$.phase'')), ''/'', JSON_EXTRACT(partition_data_position, ''$.rows''), ''/'', JSON_EXTRACT(partition_data_position, ''$.rows_in'')) FROM partman.part_config WHERE table_name = ''r''',
                  'in/12/0', 'position: phase in, 12 staged, none copied back');
CALL tap.query_is('SELECT COUNT(*) FROM t.r_pmax_stage', '12', 'all rows staged');
CALL tap.query_is('SELECT COUNT(*) FROM t.r', '0', 'the table is empty between the phases');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.r'', NULL, ''{"method": "stage", "batch_size": 4, "batches": 1}'')', 'resume: one batch of phase in');
CALL tap.query_is('SELECT CONCAT(JSON_UNQUOTE(JSON_EXTRACT(partition_data_position, ''$.phase'')), ''/'', JSON_EXTRACT(partition_data_position, ''$.rows''), ''/'', JSON_EXTRACT(partition_data_position, ''$.rows_in'')) FROM partman.part_config WHERE table_name = ''r''',
                  'in/12/4', 'position: 4 rows copied back');
CALL tap.query_is('SELECT COUNT(*) FROM t.r_pmax_stage', '8', 'eight rows still staged');
CALL tap.query_is('SELECT (SELECT COUNT(*) FROM t.r) + (SELECT COUNT(*) FROM t.r_pmax_stage)', '12', 'no row lost between the phases');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.r'', NULL, ''{"method": "stage", "batch_size": 4}'')', 'resume to the end');
CALL tap.query_is('SELECT COUNT(*) FROM t.r', '12', 'all rows back');
CALL tap.hasnt_table('t', 'r_pmax_stage', 'staging table dropped');
CALL tap.query_is('SELECT CONCAT(partition_data_in_progress, ''/'', partition_data_position IS NULL) FROM partman.part_config WHERE table_name = ''r''', '0/1', 'marker and position cleared');
CALL tap.partition_rows_is('t', 'r', 'pmax', 0, 'resumed: pmax empty');

-- refusals that touch nothing
CREATE TABLE t.q (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id));
CREATE TABLE t.np (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.np', 'created_at', '1 day', '{"premake": 1, "pmax": false}');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.p'', NULL, ''{"method": "copy"}'')', '^partman: option method must be ''reorganize'' or ''stage''', 'bad method');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.p'', ''t.q'', ''{"method": "stage"}'')', '^partman: option method needs a pmax drain', 'method with a source table');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.p'', NULL, ''{"allow_triggers": true}'')', '^partman: option allow_triggers needs', 'allow_triggers without stage');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.p'', NULL, ''{"stage_table": "x"}'')', '^partman: option stage_table needs', 'stage_table without stage');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.p'', NULL, ''{"method": "stage", "stage_table": 5}'')', '^partman: option stage_table must be a table name', 'stage_table not a name');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.np'', NULL, ''{"method": "stage"}'')', '^partman: the table has no pmax partition', 'no pmax: nothing to drain');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE partition_data_in_progress = 1', '0', 'refusals leave no marker');

-- a staging table that already exists, and a custom name (the method is case-insensitive)
CREATE TABLE t.e (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.e', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.e SELECT id, created_at, v FROM t.p WHERE id <= 6;
CREATE TABLE t.e_pmax_stage (x INT NULL);
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.e'', NULL, ''{"method": "stage"}'')', '^partman: staging table already exists: t.e_pmax_stage', 'staging table exists');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''e''', '0', 'no marker after that refusal');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.e'', NULL, ''{"method": "STAGE", "stage_table": "e_tmp", "batch_size": 3}'')', 'custom staging table');
CALL tap.partition_rows_is('t', 'e', 'pmax', 0, 'custom: pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.e', '6', 'custom: no row lost');
CALL tap.hasnt_table('t', 'e_tmp', 'custom: staging table dropped');
CALL tap.has_table('t', 'e_pmax_stage', 'the other table is untouched');

-- triggers: refused unless allow_triggers; they fire for the rows copied back
CREATE TABLE t.g (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.g', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.g SELECT id, created_at, v FROM t.p WHERE id <= 6;
CREATE TABLE t.g_audit (id BIGINT NOT NULL);
CREATE TRIGGER t.g_ai AFTER INSERT ON t.g FOR EACH ROW INSERT INTO t.g_audit VALUES (NEW.id);
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.g'', NULL, ''{"method": "stage"}'')', '^partman: the table has triggers', 'triggers: refused');
CALL tap.hasnt_table('t', 'g_pmax_stage', 'triggers: no staging table made');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''g''', '0', 'triggers: no marker');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.g'', NULL, ''{"method": "stage", "allow_triggers": true}'')', 'allow_triggers');
CALL tap.partition_rows_is('t', 'g', 'pmax', 0, 'triggers: pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.g', '6', 'triggers: no row lost');
CALL tap.query_is('SELECT COUNT(*) FROM t.g_audit', '6', 'the insert trigger fired for each row copied back');

-- an unfinished REORGANIZE drain is not resumed with the other method
CREATE TABLE t.w (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.w', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.w SELECT id, created_at, v FROM t.p WHERE id <= 12;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.w'', NULL, ''{"batch_size": 4, "batches": 1}'')', 'reorganize drain, one slice');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.w'', NULL, ''{"method": "stage"}'')',
                   '^partman: an unfinished reorganize drain exists; run it again with option method reorganize', 'stage refused over a reorganize position');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.w'', NULL, ''{"method": "reorganize", "batch_size": 4}'')', 'reorganize resumes');
CALL tap.partition_rows_is('t', 'w', 'pmax', 0, 'reorganize: pmax empty');

-- a composite primary key, batches that cut across it
CREATE TABLE t.c (tenant INT NOT NULL, id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (tenant, id, created_at));
CALL partman.create_partition('t.c', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.c SELECT MOD(n, 3), n, TIMESTAMP('2026-11-20 00:00:00') + INTERVAL n * 7 HOUR
  FROM (SELECT a.N + b.N * 10 + 1 AS n FROM (SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5 UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9) a,
                                          (SELECT 0 N UNION SELECT 1) b) x;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.c'', NULL, ''{"method": "stage", "batch_size": 6}'')', 'composite key');
CALL tap.partition_rows_is('t', 'c', 'pmax', 0, 'composite: pmax empty');
CALL tap.query_is('SELECT COUNT(*) FROM t.c', '20', 'composite: no row lost');
CALL tap.query_is('SELECT SUM(id) FROM t.c', '210', 'composite: ids intact');
CALL tap.hasnt_table('t', 'c_pmax_stage', 'composite: staging table dropped');

-- a duplicate key that appeared in the table meanwhile fails that batch; fix it and run again
CREATE TABLE t.f (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.f', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.f SELECT id, created_at, v FROM t.p WHERE id <= 8;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.f'', NULL, ''{"method": "stage", "batch_size": 4, "batches": 2}'')', 'all rows staged, stopped before the first batch back');
INSERT INTO t.f SELECT id, created_at, v FROM t.p WHERE id = 6;
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.f'', NULL, ''{"method": "stage", "batch_size": 4}'')', '^partman: batch failed, rolled back: errno 1062: Duplicate entry', 'duplicate key in the second batch back');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''f'' AND action = ''partition_data'' AND status = ''error'' AND message LIKE ''errno 1062:%''', '1', 'error row carries the errno');
CALL tap.query_is('SELECT COUNT(*) FROM t.f_pmax_stage', '4', 'the failed batch stays staged');
CALL tap.query_is('SELECT CONCAT(partition_data_in_progress, '' '', JSON_UNQUOTE(JSON_EXTRACT(partition_data_position, ''$.phase'')), '' '', JSON_EXTRACT(partition_data_position, ''$.rows_in'')) FROM partman.part_config WHERE table_name = ''f''',
                  '1 in 4', 'marker kept, position at the last good batch');
DELETE FROM t.f WHERE id = 6;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.f'', NULL, ''{"method": "stage", "batch_size": 4}'')', 'rerun resumes');
CALL tap.query_is('SELECT COUNT(*) FROM t.f', '8', 'all rows in the table');
CALL tap.hasnt_table('t', 'f_pmax_stage', 'staging table dropped after the rerun');

-- the default method is the REORGANIZE slices
CREATE TABLE t.d (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.d', 'created_at', '1 day', '{"premake": 1}');
INSERT INTO t.d SELECT id, created_at, v FROM t.p WHERE id <= 5;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d'', NULL, ''{"method": "Reorganize"}'')', 'method reorganize, any case');
CALL tap.partition_rows_is('t', 'd', 'pmax', 0, 'reorganize: pmax empty');
CALL tap.hasnt_table('t', 'd_pmax_stage', 'no staging table');

-- a primary key that cannot be paged (binary) is refused
SET SESSION time_zone = '+00:00';
CREATE TABLE t.u (id BINARY(16) NOT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.u', 'id', '1 day', '{"premake": 1, "uuid": "v7"}');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.u'', NULL, ''{"method": "stage"}'')', '^partman: primary key column id has a type that cannot be paged', 'binary key refused');

CALL tap.finish();
