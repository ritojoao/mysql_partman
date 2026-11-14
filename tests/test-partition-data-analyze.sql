-- partition_data_proc option "analyze": ANALYZE TABLE on the managed table once, when the run has finished. Absent
-- or false: no ANALYZE. Not run after a stop by batches, only when the resumed run finishes. An invalid value is
-- refused before anything moves. Works for a source copy and both pmax drain methods. An unknown option is refused.
CALL tap.plan(29);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.src (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.src VALUES (1, 10), (2, 20), (3, 30), (4, 40), (5, 50), (6, 60);

-- option absent: no ANALYZE
CREATE TABLE t.n_abs (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_abs', 'id', '4', '{"premake": 1}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_abs'', ''t.src'', ''{"batch_size": 4}'')', 'absent: copy');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_abs', '6', 'absent: all rows copied');
CALL tap.log_count_is('t.n_abs', 'analyze', NULL, 0, 'absent: no analyze row');

-- true: one ANALYZE after the last batch, however many batches
CREATE TABLE t.n_true (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_true', 'id', '4', '{"premake": 1}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_true'', ''t.src'', ''{"batch_size": 2, "analyze": true}'')', 'true: copy in three batches');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_true', '6', 'true: all rows copied');
CALL tap.log_count_is('t.n_true', 'analyze', 'ok', 1, 'true: one analyze ok row');
CALL tap.log_count_is('t.n_true', 'analyze', 'error', 0, 'true: no analyze error');
CALL tap.query_is('SELECT statement FROM partman.part_log WHERE table_name = ''n_true'' AND action = ''analyze''', 'ANALYZE TABLE `t`.`n_true`', 'true: statement');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''n_true'' AND action = ''partition_data'' AND message = ''done: 6 rows''', '1', 'true: done logged');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''n_true''', '0', 'true: marker cleared');

-- 1 is true, false and 0 are false
CREATE TABLE t.n_one (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_one', 'id', '4', '{"premake": 1}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_one'', ''t.src'', ''{"analyze": 1}'')', 'one: copy');
CALL tap.log_count_is('t.n_one', 'analyze', 'ok', 1, 'one: one analyze ok row');
CREATE TABLE t.n_false (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_false', 'id', '4', '{"premake": 1}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_false'', ''t.src'', ''{"analyze": false}'')', 'false: copy');
CALL tap.log_count_is('t.n_false', 'analyze', NULL, 0, 'false: no analyze row');
CREATE TABLE t.n_zero (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_zero', 'id', '4', '{"premake": 1}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_zero'', ''t.src'', ''{"analyze": 0}'')', 'zero: copy');
CALL tap.log_count_is('t.n_zero', 'analyze', NULL, 0, 'zero: no analyze row');

-- invalid values and the dry run key (there is none): refused before any row moves
CREATE TABLE t.n_bad (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_bad', 'id', '4', '{"premake": 1}');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.n_bad'', ''t.src'', ''{"analyze": "yes"}'')', '^partman: option analyze must be true, false, 1 or 0$', 'invalid: a string is refused');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.n_bad'', ''t.src'', ''{"analyze": 2}'')', '^partman: option analyze must be true, false, 1 or 0$', 'invalid: 2 is refused');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.n_bad'', ''t.src'', ''{"no_such_option": true}'')', '^partman: unknown option no_such_option$', 'unknown option refused');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_bad', '0', 'invalid: nothing copied');
CALL tap.log_count_is('t.n_bad', 'partition_data', NULL, 0, 'invalid: no partition_data row');

-- stopped by batches: no ANALYZE; the resumed run that finishes does it, once
CREATE TABLE t.n_stop (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_stop', 'id', '4', '{"premake": 1}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_stop'', ''t.src'', ''{"batch_size": 2, "batches": 1, "analyze": true}'')', 'stop: first run stops after one batch');
CALL tap.log_count_is('t.n_stop', 'analyze', NULL, 0, 'stop: no analyze row yet');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_stop'', ''t.src'', ''{"batch_size": 2, "analyze": true}'')', 'stop: resume to the end');
CALL tap.log_count_is('t.n_stop', 'analyze', 'ok', 1, 'stop: one analyze ok row after the finish');

-- pmax drain, both methods: rows 100 to 105 wait in pmax
CREATE TABLE t.n_pm (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_pm', 'id', '4', '{"premake": 1}');
INSERT INTO t.n_pm SELECT id + 99, v FROM t.src;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_pm'', NULL, ''{"batch_size": 3, "analyze": true}'')', 'n_pm: drain with analyze');
CALL tap.log_count_is('t.n_pm', 'analyze', 'ok', 1, 'n_pm: one analyze ok row');
CREATE TABLE t.n_st (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_st', 'id', '4', '{"premake": 1}');
INSERT INTO t.n_st SELECT id + 99, v FROM t.src;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_st'', NULL, ''{"method": "stage", "batch_size": 3, "analyze": true}'')', 'n_st: drain with analyze');
CALL tap.log_count_is('t.n_st', 'analyze', 'ok', 1, 'n_st: one analyze ok row');

CALL tap.finish();
