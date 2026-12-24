-- a rerun over a finished copy that stops early keeps skipping the keys the target holds when it resumes,
-- in both orders, after a batch that copied nothing and after one that copied rows.
CALL tap.plan(12);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.s (id BIGINT NOT NULL PRIMARY KEY, created_at DATETIME NOT NULL);
INSERT INTO t.s VALUES (1, '2026-11-10'), (2, '2026-11-10'), (3, '2026-11-10'), (4, '2026-11-10'), (5, '2026-11-10'), (6, '2026-11-10');
CREATE TABLE t.d (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.d', 'created_at', '1 day', '{"start_partition": "2026-11-10", "premake": 1}');
CALL partman.partition_data_proc('t.d', 't.s', '{"batch_size": 2}');

-- ASC: the first batch of the rerun copies nothing
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d'', ''t.s'', ''{"batch_size": 2, "batches": 1}'')', 'asc: stop after one batch');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d'', ''t.s'', ''{"batch_size": 2, "batches": 1}'')', 'asc: second batch');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d'', ''t.s'', ''{"batch_size": 2}'')', 'asc: to the end');
CALL tap.query_is('SELECT COUNT(*) FROM t.d', '6', 'asc: nothing copied twice');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''d''', '0', 'asc: no marker');

-- DESC: the target holds the highest key of the source and lacks the next ones, so the first batch copies a row
INSERT INTO t.s VALUES (0, '2026-11-10'), (7, '2026-11-10'), (8, '2026-11-10'), (9, '2026-11-10');
INSERT INTO t.d VALUES (9, '2026-11-10');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d'', ''t.s'', ''{"batch_size": 2, "order": "DESC", "batches": 1}'')', 'desc: stop after progress');
CALL tap.query_is('SELECT JSON_EXTRACT(partition_data_position, ''$.rows'') FROM partman.part_config WHERE table_name = ''d''', '1', 'desc: one row copied');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d'', ''t.s'', ''{"batch_size": 2, "order": "DESC", "batches": 1}'')', 'desc: resume');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.d'', ''t.s'', ''{"batch_size": 2, "order": "DESC"}'')', 'desc: to the end');
CALL tap.query_is('SELECT COUNT(*) FROM t.d', '10', 'desc: every row once');
CALL tap.query_is('SELECT COUNT(DISTINCT id) FROM t.d', '10', 'desc: no duplicate');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''d''', '0', 'desc: no marker');

CALL tap.finish();
