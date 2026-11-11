-- partition_data_proc load-aware throttling: options max_threads_running, max_history_length, max_applier_queue and max_wait. With a
-- limit given, the run reads the server load before each batch and, while it is over the limit, sleeps 1 second and
-- reads again; a pause longer than max_wait stops the run before the batch, with the position kept, and logs
-- 'paused: <status> <value> > <limit> for <n> s, run stopped'. A real load cannot be forced, so the tests replace the
-- value read from the server with the session variables @partman_test_threads_running and
-- @partman_test_history_length and @partman_test_applier_queue (see _load_check). max_wait without a limit and invalid values are refused.
CALL tap.plan(55);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
SET @partman_test_threads_running = NULL;
SET @partman_test_history_length = NULL;
SET @partman_test_applier_queue = NULL;

CREATE TABLE t.src (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.src VALUES (1, 10), (2, 20), (3, 30), (4, 40), (5, 50), (6, 60);

-- limits far above any real load: the run completes as without them
CREATE TABLE t.n_ok (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_ok', 'id', '4', '{"premake": 1}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_ok'', ''t.src'', ''{"batch_size": 2, "max_threads_running": 100000, "max_history_length": 2000000000}'')', 'ok: copy with both limits');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_ok', '6', 'ok: all rows copied');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''n_ok'' AND action = ''partition_data'' AND message = ''done: 6 rows''', '1', 'ok: done logged');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''n_ok'' AND message LIKE ''paused:%''', '0', 'ok: no pause logged');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''n_ok''', '0', 'ok: marker cleared');

-- a pause that outlasts max_wait: one batch moved, then the load is forced over the limit
CREATE TABLE t.n_p (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_p', 'id', '4', '{"premake": 1}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_p'', ''t.src'', ''{"batch_size": 2, "batches": 1}'')', 'pause: first batch');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_p', '2', 'pause: two rows moved');
SET @partman_test_threads_running = 100;
SET @t0 = SYSDATE(6);
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_p'', ''t.src'', ''{"batch_size": 2, "max_threads_running": 1, "max_wait": 1}'')', 'pause: the call returns');
SET @t1 = SYSDATE(6);
CALL tap.query_is('SELECT TIMESTAMPDIFF(MICROSECOND, @t0, @t1) BETWEEN 900000 AND 15000000', '1', 'pause: it waited about max_wait seconds');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_p', '2', 'pause: no row moved by the paused call');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''n_p''', '1', 'pause: marker kept');
CALL tap.query_is('SELECT JSON_EXTRACT(partition_data_position, ''$.rows'') FROM partman.part_config WHERE table_name = ''n_p''', '2', 'pause: position kept');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''n_p'' AND action = ''partition_data'' AND status = ''ok'' AND message = ''paused: Threads_running 100 > 1 for 1 s, run stopped''', '1', 'pause: logged');
SET @partman_test_threads_running = NULL;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_p'', ''t.src'', ''{"batch_size": 2, "max_threads_running": 100000}'')', 'resume: the run finishes');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_p', '6', 'resume: all rows copied');
CALL tap.query_is('SELECT SUM(id) FROM t.n_p', '21', 'resume: no row twice');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_p PARTITION (pmax)', '0', 'resume: nothing in pmax');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''n_p''', '0', 'resume: marker cleared');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''n_p'' AND message = ''done: 6 rows''', '1', 'resume: done logged');

-- max_wait 0: stops at once, without sleeping
CREATE TABLE t.n_z (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_z', 'id', '4', '{"premake": 1}');
SET @partman_test_threads_running = 100;
SET @t0 = SYSDATE(6);
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_z'', ''t.src'', ''{"max_threads_running": 1, "max_wait": 0}'')', 'zero: the call returns');
SET @t1 = SYSDATE(6);
CALL tap.query_is('SELECT TIMESTAMPDIFF(MICROSECOND, @t0, @t1) < 900000', '1', 'zero: no sleep');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_z', '0', 'zero: no row moved');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''n_z'' AND message = ''paused: Threads_running 100 > 1 for 0 s, run stopped''', '1', 'zero: logged');
SET @partman_test_threads_running = NULL;

-- history list length
CREATE TABLE t.n_h (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_h', 'id', '4', '{"premake": 1}');
SET @partman_test_history_length = 500;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_h'', ''t.src'', ''{"max_history_length": 100, "max_wait": 0}'')', 'history: paused call returns');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''n_h'' AND message = ''paused: history list length 500 > 100 for 0 s, run stopped''', '1', 'history: logged');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_h', '0', 'history: no row moved');
SET @partman_test_history_length = NULL;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_h'', ''t.src'', ''{"max_history_length": 2000000000}'')', 'history: resume');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_h', '6', 'history: all rows copied');

-- applier queue (Group Replication): not exceeded, then paused, then resumed
CREATE TABLE t.n_a (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_a', 'id', '4', '{"premake": 1}');
SET @partman_test_applier_queue = 5;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_a'', ''t.src'', ''{"batch_size": 2, "max_applier_queue": 100}'')', 'applier: value below the limit, copy runs');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_a', '6', 'applier: all rows copied');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''n_a'' AND message LIKE ''paused:%''', '0', 'applier: no pause logged');
CREATE TABLE t.n_a2 (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_a2', 'id', '4', '{"premake": 1}');
SET @partman_test_applier_queue = 900;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_a2'', ''t.src'', ''{"max_applier_queue": 500, "max_wait": 0}'')', 'applier: paused call returns');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''n_a2'' AND action = ''partition_data'' AND status = ''ok'' AND message = ''paused: applier queue 900 > 500 for 0 s, run stopped''', '1', 'applier: logged');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_a2', '0', 'applier: no row moved');
SET @partman_test_applier_queue = NULL;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_a2'', ''t.src'', ''{"max_applier_queue": 2000000000}'')', 'applier: resume');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_a2', '6', 'applier: all rows copied after the resume');

-- pmax drain: rows 100 to 105 wait in pmax
CREATE TABLE t.n_pm (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_pm', 'id', '4', '{"premake": 1}');
INSERT INTO t.n_pm SELECT id + 99, v FROM t.src;
SET @partman_test_threads_running = 100;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_pm'', NULL, ''{"batch_size": 3, "max_threads_running": 1, "max_wait": 0}'')', 'drain: paused call returns');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_pm PARTITION (pmax)', '6', 'drain: pmax untouched');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''n_pm'' AND message = ''paused: Threads_running 100 > 1 for 0 s, run stopped''', '1', 'drain: logged');
SET @partman_test_threads_running = NULL;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_pm'', NULL, ''{"batch_size": 3, "max_threads_running": 100000}'')', 'drain: resume');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_pm PARTITION (pmax)', '0', 'drain: pmax empty');

-- invalid values and max_wait alone: refused before any row moves
CREATE TABLE t.n_bad (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_bad', 'id', '4', '{"premake": 1}');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.n_bad'', ''t.src'', ''{"max_threads_running": 0}'')', '^partman: option max_threads_running must be an integer from 1 to 2147483647 or null$', 'invalid: max_threads_running 0');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.n_bad'', ''t.src'', ''{"max_threads_running": -5}'')', '^partman: option max_threads_running must be an integer from 1 to 2147483647 or null$', 'invalid: max_threads_running negative');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.n_bad'', ''t.src'', ''{"max_threads_running": "5"}'')', '^partman: option max_threads_running must be an integer from 1 to 2147483647 or null$', 'invalid: max_threads_running string');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.n_bad'', ''t.src'', ''{"max_threads_running": 1.5}'')', '^partman: option max_threads_running must be an integer from 1 to 2147483647 or null$', 'invalid: max_threads_running fraction');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.n_bad'', ''t.src'', ''{"max_history_length": 0}'')', '^partman: option max_history_length must be an integer from 1 to 2147483647 or null$', 'invalid: max_history_length 0');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.n_bad'', ''t.src'', ''{"max_history_length": -1}'')', '^partman: option max_history_length must be an integer from 1 to 2147483647 or null$', 'invalid: max_history_length negative');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.n_bad'', ''t.src'', ''{"max_applier_queue": 0}'')', '^partman: option max_applier_queue must be an integer from 1 to 2147483647 or null$', 'invalid: max_applier_queue 0');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.n_bad'', ''t.src'', ''{"max_applier_queue": -1}'')', '^partman: option max_applier_queue must be an integer from 1 to 2147483647 or null$', 'invalid: max_applier_queue negative');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.n_bad'', ''t.src'', ''{"max_threads_running": 5, "max_wait": -1}'')', '^partman: option max_wait must be an integer from 0 to 86400$', 'invalid: max_wait negative');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.n_bad'', ''t.src'', ''{"max_threads_running": 5, "max_wait": 1.5}'')', '^partman: option max_wait must be an integer from 0 to 86400$', 'invalid: max_wait fraction');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.n_bad'', ''t.src'', ''{"max_wait": 5}'')', '^partman: option max_wait needs option max_threads_running, max_history_length or max_applier_queue$', 'max_wait alone is refused');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.n_bad'', ''t.src'', ''{"max_threads_running": null, "max_wait": 5}'')', '^partman: option max_wait needs option max_threads_running, max_history_length or max_applier_queue$', 'max_wait with both limits null is refused');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_bad', '0', 'invalid: nothing copied');
CALL tap.log_count_is('t.n_bad', 'partition_data', NULL, 0, 'invalid: no partition_data row');

SET @partman_test_threads_running = NULL;
SET @partman_test_history_length = NULL;
SET @partman_test_applier_queue = NULL;
CALL tap.finish();
