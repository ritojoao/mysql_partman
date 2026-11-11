-- undo_partition_proc load-aware throttling: options max_threads_running, max_history_length, max_applier_queue and
-- max_wait, as in partition_data_proc. With a limit given, the run reads the server load before each batch and, while
-- it is over the limit, sleeps 1 second and reads again; a pause longer than max_wait stops the run before the batch,
-- with the undo marker kept so that a later call continues, and logs 'paused: <status> <value> > <limit> for <n> s,
-- run stopped' (action undo). A real load cannot be forced, so the tests replace the value read from the server with
-- the session variables @partman_test_threads_running, @partman_test_history_length and @partman_test_applier_queue
-- (see _load_check). max_wait without a limit and invalid values are refused.
CALL tap.plan(41);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
SET @partman_test_threads_running = NULL;
SET @partman_test_history_length = NULL;
SET @partman_test_applier_queue = NULL;

-- limits far above any real load: the run completes as without them
CREATE TABLE t.u_ok (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.u_ok', 'created_at', '1 day', '{"premake": 2}');
INSERT INTO t.u_ok VALUES (1, '2026-11-10 01:00:00', 1), (2, '2026-11-10 02:00:00', 2), (3, '2026-11-11 01:00:00', 3),
  (4, '2026-11-11 02:00:00', 4), (5, '2026-11-12 01:00:00', 5), (6, '2026-11-12 02:00:00', 6);
CREATE TABLE t.u_ok_plain (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));

CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.u_ok'', ''t.u_ok_plain'', ''{"batch_size": 2, "max_threads_running": 100000, "max_history_length": 2000000000, "max_applier_queue": 2000000000}'')', 'ok: undo with all three limits');
CALL tap.query_is('SELECT COUNT(*) FROM t.u_ok_plain', '6', 'ok: all rows moved');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''u_ok''', '0', 'ok: part_config row deleted');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''u_ok'' AND message LIKE ''paused:%''', '0', 'ok: no pause logged');

-- Threads_running forced over the limit: max_wait 0 stops before the first batch, a later call resumes
CREATE TABLE t.u_t (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.u_t', 'created_at', '1 day', '{"premake": 2}');
INSERT INTO t.u_t VALUES (1, '2026-11-10 01:00:00', 1), (2, '2026-11-10 02:00:00', 2), (3, '2026-11-11 01:00:00', 3),
  (4, '2026-11-11 02:00:00', 4), (5, '2026-11-12 01:00:00', 5), (6, '2026-11-12 02:00:00', 6);
CREATE TABLE t.u_t_plain (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));

SET @partman_test_threads_running = 100;
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.u_t'', ''t.u_t_plain'', ''{"batch_size": 2, "max_threads_running": 1, "max_wait": 0}'')', 'threads: the paused call returns');
CALL tap.query_is('SELECT COUNT(*) FROM t.u_t_plain', '0', 'threads: no row moved');
CALL tap.query_is('SELECT COUNT(*) FROM t.u_t', '6', 'threads: all rows still in the table');
CALL tap.query_is('SELECT undo_in_progress FROM partman.part_config WHERE table_name = ''u_t''', '1', 'threads: undo marker kept');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''u_t'' AND action = ''undo'' AND status = ''ok'' AND message = ''paused: Threads_running 100 > 1 for 0 s, run stopped''', '1', 'threads: logged');
SET @partman_test_threads_running = NULL;
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.u_t'', ''t.u_t_plain'', ''{"batch_size": 2, "max_threads_running": 100000}'')', 'threads: resume');
CALL tap.query_is('SELECT COUNT(*) FROM t.u_t_plain', '6', 'threads: all rows moved after the resume');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''u_t''', '0', 'threads: part_config row deleted');
CALL tap.query_is('SELECT SUM(v) FROM t.u_t_plain', '21', 'threads: no row twice');

-- history list length: one batch moved, then a pause that outlasts max_wait
CREATE TABLE t.u_h (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.u_h', 'created_at', '1 day', '{"premake": 2}');
INSERT INTO t.u_h VALUES (1, '2026-11-10 01:00:00', 1), (2, '2026-11-10 02:00:00', 2), (3, '2026-11-11 01:00:00', 3),
  (4, '2026-11-11 02:00:00', 4), (5, '2026-11-12 01:00:00', 5), (6, '2026-11-12 02:00:00', 6);
CREATE TABLE t.u_h_plain (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));

CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.u_h'', ''t.u_h_plain'', ''{"batch_size": 2, "batches": 1}'')', 'history: first batch');
CALL tap.query_is('SELECT COUNT(*) FROM t.u_h_plain', '2', 'history: two rows moved');
SET @partman_test_history_length = 500;
SET @t0 = SYSDATE(6);
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.u_h'', ''t.u_h_plain'', ''{"batch_size": 2, "max_history_length": 100, "max_wait": 1}'')', 'history: the paused call returns');
SET @t1 = SYSDATE(6);
CALL tap.query_is('SELECT TIMESTAMPDIFF(MICROSECOND, @t0, @t1) BETWEEN 900000 AND 15000000', '1', 'history: it waited about max_wait seconds');
CALL tap.query_is('SELECT COUNT(*) FROM t.u_h_plain', '2', 'history: no row moved by the paused call');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''u_h'' AND action = ''undo'' AND status = ''ok'' AND message = ''paused: history list length 500 > 100 for 1 s, run stopped''', '1', 'history: logged');
CALL tap.query_is('SELECT undo_in_progress FROM partman.part_config WHERE table_name = ''u_h''', '1', 'history: undo marker kept');
SET @partman_test_history_length = NULL;
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.u_h'', ''t.u_h_plain'', ''{"batch_size": 2, "max_history_length": 2000000000}'')', 'history: resume');
CALL tap.query_is('SELECT COUNT(*) FROM t.u_h_plain', '6', 'history: all rows moved after the resume');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''u_h''', '0', 'history: part_config row deleted');

-- applier queue (Group Replication)
CREATE TABLE t.u_a (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.u_a', 'created_at', '1 day', '{"premake": 2}');
INSERT INTO t.u_a VALUES (1, '2026-11-10 01:00:00', 1), (2, '2026-11-10 02:00:00', 2), (3, '2026-11-11 01:00:00', 3),
  (4, '2026-11-11 02:00:00', 4), (5, '2026-11-12 01:00:00', 5), (6, '2026-11-12 02:00:00', 6);
CREATE TABLE t.u_a_plain (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));

SET @partman_test_applier_queue = 900;
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.u_a'', ''t.u_a_plain'', ''{"batch_size": 2, "max_applier_queue": 500, "max_wait": 0}'')', 'applier: the paused call returns');
CALL tap.query_is('SELECT COUNT(*) FROM t.u_a_plain', '0', 'applier: no row moved');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''u_a'' AND action = ''undo'' AND status = ''ok'' AND message = ''paused: applier queue 900 > 500 for 0 s, run stopped''', '1', 'applier: logged');
SET @partman_test_applier_queue = NULL;
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.u_a'', ''t.u_a_plain'', ''{"batch_size": 2, "max_applier_queue": 2000000000}'')', 'applier: resume');
CALL tap.query_is('SELECT COUNT(*) FROM t.u_a_plain', '6', 'applier: all rows moved after the resume');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''u_a''', '0', 'applier: part_config row deleted');

-- invalid values and max_wait alone: refused before any row moves
CREATE TABLE t.u_bad (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.u_bad', 'created_at', '1 day', '{"premake": 2}');
INSERT INTO t.u_bad VALUES (1, '2026-11-10 01:00:00', 1), (2, '2026-11-10 02:00:00', 2), (3, '2026-11-11 01:00:00', 3),
  (4, '2026-11-11 02:00:00', 4), (5, '2026-11-12 01:00:00', 5), (6, '2026-11-12 02:00:00', 6);
CREATE TABLE t.u_bad_plain (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));

CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.u_bad'', ''t.u_bad_plain'', ''{"max_threads_running": 0}'')', '^partman: option max_threads_running must be an integer from 1 to 2147483647 or null$', 'invalid: max_threads_running 0');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.u_bad'', ''t.u_bad_plain'', ''{"max_threads_running": -1}'')', '^partman: option max_threads_running must be an integer from 1 to 2147483647 or null$', 'invalid: max_threads_running negative');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.u_bad'', ''t.u_bad_plain'', ''{"max_history_length": 0}'')', '^partman: option max_history_length must be an integer from 1 to 2147483647 or null$', 'invalid: max_history_length 0');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.u_bad'', ''t.u_bad_plain'', ''{"max_history_length": -1}'')', '^partman: option max_history_length must be an integer from 1 to 2147483647 or null$', 'invalid: max_history_length negative');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.u_bad'', ''t.u_bad_plain'', ''{"max_applier_queue": 0}'')', '^partman: option max_applier_queue must be an integer from 1 to 2147483647 or null$', 'invalid: max_applier_queue 0');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.u_bad'', ''t.u_bad_plain'', ''{"max_applier_queue": -1}'')', '^partman: option max_applier_queue must be an integer from 1 to 2147483647 or null$', 'invalid: max_applier_queue negative');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.u_bad'', ''t.u_bad_plain'', ''{"max_threads_running": 5, "max_wait": -1}'')', '^partman: option max_wait must be an integer from 0 to 86400$', 'invalid: max_wait negative');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.u_bad'', ''t.u_bad_plain'', ''{"max_threads_running": 5, "max_wait": 1.5}'')', '^partman: option max_wait must be an integer from 0 to 86400$', 'invalid: max_wait fraction');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.u_bad'', ''t.u_bad_plain'', ''{"max_wait": 5}'')', '^partman: option max_wait needs option max_threads_running, max_history_length or max_applier_queue$', 'max_wait alone is refused');
CALL tap.throws_ok('CALL partman.undo_partition_proc(''t.u_bad'', ''t.u_bad_plain'', ''{"max_threads_running": null, "max_history_length": null, "max_applier_queue": null, "max_wait": 5}'')', '^partman: option max_wait needs option max_threads_running, max_history_length or max_applier_queue$', 'max_wait with all limits null is refused');
CALL tap.query_is('SELECT COUNT(*) FROM t.u_bad', '6', 'invalid: rows untouched');
CALL tap.query_is('SELECT undo_in_progress FROM partman.part_config WHERE table_name = ''u_bad''', '0', 'invalid: no undo marker');

SET @partman_test_threads_running = NULL;
SET @partman_test_history_length = NULL;
SET @partman_test_applier_queue = NULL;
CALL tap.finish();
