-- External throttle flag: part_throttle, throttle_set, throttle_clear, throttle_status and the pause it causes in
-- partition_data_proc and undo_partition_proc (see _load_check). One row = on, no row = off, an expired row = off.
-- The flag is read before every batch, whatever limit options are given; without max_wait the pause lasts up to 60
-- seconds, as for a load limit, so the tests that pause pass max_wait 0 or 1. The expiry is tested with a row written
-- in the past: tap.set_now does SET timestamp, which fixes what NOW() and UTC_TIMESTAMP() return in this session (not
-- SYSDATE()), so waiting for the flag to expire would never end.
CALL tap.plan(75);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
SET @partman_test_threads_running = NULL;
SET @partman_test_history_length = NULL;
SET @partman_test_applier_queue = NULL;

-- off by default
CALL tap.query_is('SELECT partman.throttle_status()', 'off', 'default: status off');
CALL tap.query_is('SELECT COALESCE(partman._throttle_reason(), ''null'')', 'null', 'default: no reason');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_throttle', '0', 'default: no row');

-- set, replace, clear
CALL tap.lives_ok('CALL partman.throttle_set(''replica r1 lag 99 s > 30'', 120)', 'set: with an expiry');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_throttle', '1', 'set: one row');
CALL tap.query_is('SELECT partman._throttle_reason()', 'replica r1 lag 99 s > 30', 'set: reason');
CALL tap.query_is('SELECT TIMESTAMPDIFF(SECOND, set_at, expires_at) FROM partman.part_throttle', '120', 'set: expires 120 seconds after set_at');
CALL tap.query_is('SELECT set_by IS NOT NULL FROM partman.part_throttle', '1', 'set: set_by recorded');
CALL tap.query_is('SELECT partman.throttle_status() LIKE ''on: replica r1 lag 99 s > 30, until % UTC''', '1', 'set: status on with the expiry');
CALL tap.lives_ok('CALL partman.throttle_set(''second'', NULL)', 'replace: without an expiry');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_throttle', '1', 'replace: still one row');
CALL tap.query_is('SELECT partman._throttle_reason()', 'second', 'replace: new reason');
CALL tap.query_is('SELECT expires_at IS NULL FROM partman.part_throttle', '1', 'replace: no expiry');
CALL tap.query_is('SELECT partman.throttle_status()', 'on: second', 'replace: status on until cleared');
CALL tap.lives_ok('CALL partman.throttle_clear()', 'clear: call');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_throttle', '0', 'clear: no row');
CALL tap.query_is('SELECT partman.throttle_status()', 'off', 'clear: status off');
CALL tap.lives_ok('CALL partman.throttle_clear()', 'clear: again, already off');

-- validation
CALL tap.throws_ok('CALL partman.throttle_set('''', 60)', '^partman: throttle_set needs a reason$', 'invalid: empty reason');
CALL tap.throws_ok('CALL partman.throttle_set(NULL, 60)', '^partman: throttle_set needs a reason$', 'invalid: NULL reason');
CALL tap.throws_ok('CALL partman.throttle_set(''   '', 60)', '^partman: throttle_set needs a reason$', 'invalid: blank reason');
CALL tap.throws_ok('CALL partman.throttle_set(''x'', 0)', '^partman: throttle_set seconds must be from 1 to 31536000 or NULL$', 'invalid: 0 seconds');
CALL tap.throws_ok('CALL partman.throttle_set(''x'', -5)', '^partman: throttle_set seconds must be from 1 to 31536000 or NULL$', 'invalid: negative seconds');
CALL tap.throws_ok('CALL partman.throttle_set(''x'', 31536001)', '^partman: throttle_set seconds must be from 1 to 31536000 or NULL$', 'invalid: more than a year');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_throttle', '0', 'invalid: nothing written');
CALL tap.throws_ok('INSERT INTO partman.part_throttle (id, reason, set_at) VALUES (2, ''x'', UTC_TIMESTAMP())', 'ck_part_throttle_id', 'invalid: the table takes only id 1');

-- an expired row counts as off
INSERT INTO partman.part_throttle (id, reason, set_at, expires_at, set_by)
VALUES (1, 'old watcher', UTC_TIMESTAMP() - INTERVAL 2 HOUR, UTC_TIMESTAMP() - INTERVAL 1 HOUR, 'test');
CALL tap.query_is('SELECT COALESCE(partman._throttle_reason(), ''null'')', 'null', 'expired: no reason');
CALL tap.query_is('SELECT partman.throttle_status()', 'off (expired: old watcher)', 'expired: status off');
CALL partman._load_check(NULL, NULL, NULL, @r);
CALL tap.query_is('SELECT COALESCE(@r, ''null'')', 'null', 'expired: _load_check finds no pause');
CALL partman.throttle_clear();

-- _load_check reads the flag whatever limits are given
CALL partman.throttle_set('replica r2 lag 50 s > 30', 60);
CALL partman._load_check(NULL, NULL, NULL, @r);
CALL tap.query_is('SELECT COALESCE(@r, ''null'')', 'throttled: replica r2 lag 50 s > 30', 'check: flag on, no limit given');
CALL partman._load_check(100000, 2000000000, 2000000000, @r);
CALL tap.query_is('SELECT COALESCE(@r, ''null'')', 'throttled: replica r2 lag 50 s > 30', 'check: flag on, limits respected');
SET @partman_test_threads_running = 100;
CALL partman._load_check(1, NULL, NULL, @r);
CALL tap.query_is('SELECT COALESCE(@r, ''null'')', 'throttled: replica r2 lag 50 s > 30', 'check: the flag comes before a load limit');
SET @partman_test_threads_running = NULL;
CALL partman._load_wait(NULL, NULL, NULL, 0, @r);
CALL tap.query_is('SELECT COALESCE(@r, ''null'')', 'throttled: replica r2 lag 50 s > 30 for 0 s', 'wait: max_wait 0 reports at once');
CALL partman.throttle_set(REPEAT('x', 255), 60);
CALL partman._load_check(NULL, NULL, NULL, @r);
CALL tap.query_is('SELECT CHAR_LENGTH(@r)', '211', 'check: a long reason is cut to 200 characters');
CALL partman.throttle_clear();
CALL partman._load_check(NULL, NULL, NULL, @r);
CALL tap.query_is('SELECT COALESCE(@r, ''null'')', 'null', 'check: flag cleared');

-- partition_data_proc: flag on and max_wait 0 stops before the first batch
CREATE TABLE t.src (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
INSERT INTO t.src VALUES (1, 10), (2, 20), (3, 30), (4, 40), (5, 50), (6, 60);
CREATE TABLE t.n_z (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_z', 'id', '4', '{"premake": 1}');
CALL partman.throttle_set('replica r1 lag 99 s > 30', 60);
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_z'', ''t.src'', ''{"batch_size": 2, "max_wait": 0}'')', 'zero: the call returns');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_z', '0', 'zero: no row moved');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''n_z'' AND action = ''partition_data'' AND status = ''ok'' AND message = ''paused: throttled: replica r1 lag 99 s > 30 for 0 s, run stopped''', '1', 'zero: reason logged');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''n_z''', '1', 'zero: marker kept');
CALL partman.throttle_clear();
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_z'', ''t.src'', ''{"batch_size": 2}'')', 'zero: resume with the flag cleared');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_z', '6', 'zero: all rows copied');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''n_z''', '0', 'zero: marker cleared');

-- a pause that outlasts max_wait after one batch, then a resume once the flag is cleared
CREATE TABLE t.n_p (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_p', 'id', '4', '{"premake": 1}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_p'', ''t.src'', ''{"batch_size": 2, "batches": 1}'')', 'pause: first batch');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_p', '2', 'pause: two rows moved');
CALL partman.throttle_set('slow replica', 60);
SET @t0 = SYSDATE(6);
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_p'', ''t.src'', ''{"batch_size": 2, "max_wait": 1}'')', 'pause: the call returns');
SET @t1 = SYSDATE(6);
CALL tap.query_is('SELECT TIMESTAMPDIFF(MICROSECOND, @t0, @t1) BETWEEN 900000 AND 15000000', '1', 'pause: it waited about max_wait seconds');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_p', '2', 'pause: no row moved by the paused call');
CALL tap.query_is('SELECT JSON_EXTRACT(partition_data_position, ''$.rows'') FROM partman.part_config WHERE table_name = ''n_p''', '2', 'pause: position kept');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''n_p'' AND action = ''partition_data'' AND status = ''ok'' AND message = ''paused: throttled: slow replica for 1 s, run stopped''', '1', 'pause: logged');
CALL partman.throttle_clear();
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_p'', ''t.src'', ''{"batch_size": 2}'')', 'resume: the run finishes');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_p', '6', 'resume: all rows copied');
CALL tap.query_is('SELECT SUM(id) FROM t.n_p', '21', 'resume: no row twice');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_p PARTITION (pmax)', '0', 'resume: nothing in pmax');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''n_p'' AND message = ''done: 6 rows''', '1', 'resume: done logged');

-- max_wait alone is valid: with the flag off it changes nothing
CREATE TABLE t.n_w (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_w', 'id', '4', '{"premake": 1}');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_w'', ''t.src'', ''{"batch_size": 2, "max_wait": 5}'')', 'wait alone: accepted with the flag off');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_w', '6', 'wait alone: all rows copied');

-- a stale flag (the watcher died) does not hold the run
CREATE TABLE t.n_e (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_e', 'id', '4', '{"premake": 1}');
INSERT INTO partman.part_throttle (id, reason, set_at, expires_at, set_by)
VALUES (1, 'old watcher', UTC_TIMESTAMP() - INTERVAL 2 HOUR, UTC_TIMESTAMP() - INTERVAL 1 HOUR, 'test');
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_e'', ''t.src'', ''{"batch_size": 3}'')', 'stale: the run is not held');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_e', '6', 'stale: all rows copied');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''n_e'' AND message LIKE ''paused:%''', '0', 'stale: no pause logged');
CALL partman.throttle_clear();

-- pmax drain: rows 100 to 105 wait in pmax
CREATE TABLE t.n_pm (id BIGINT NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.create_partition('t.n_pm', 'id', '4', '{"premake": 1}');
INSERT INTO t.n_pm SELECT id + 99, v FROM t.src;
CALL partman.throttle_set('drain test', 60);
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_pm'', NULL, ''{"batch_size": 3, "max_wait": 0}'')', 'drain: paused call returns');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_pm PARTITION (pmax)', '6', 'drain: pmax untouched');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''n_pm'' AND message = ''paused: throttled: drain test for 0 s, run stopped''', '1', 'drain: logged');
CALL partman.throttle_clear();
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.n_pm'', NULL, ''{"batch_size": 3}'')', 'drain: resume');
CALL tap.query_is('SELECT COUNT(*) FROM t.n_pm PARTITION (pmax)', '0', 'drain: pmax empty');

-- undo_partition_proc
CREATE TABLE t.u_t (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.u_t', 'created_at', '1 day', '{"premake": 2}');
INSERT INTO t.u_t VALUES (1, '2026-11-10 01:00:00', 1), (2, '2026-11-10 02:00:00', 2), (3, '2026-11-11 01:00:00', 3),
  (4, '2026-11-11 02:00:00', 4), (5, '2026-11-12 01:00:00', 5), (6, '2026-11-12 02:00:00', 6);
CREATE TABLE t.u_t_plain (id BIGINT NOT NULL, created_at DATETIME NOT NULL, v INT NULL, PRIMARY KEY (id));
CALL partman.throttle_set('undo test', 60);
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.u_t'', ''t.u_t_plain'', ''{"batch_size": 2, "max_wait": 0}'')', 'undo: the paused call returns');
CALL tap.query_is('SELECT COUNT(*) FROM t.u_t_plain', '0', 'undo: no row moved');
CALL tap.query_is('SELECT undo_in_progress FROM partman.part_config WHERE table_name = ''u_t''', '1', 'undo: marker kept');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE table_name = ''u_t'' AND action = ''undo'' AND status = ''ok'' AND message = ''paused: throttled: undo test for 0 s, run stopped''', '1', 'undo: logged');
CALL partman.throttle_clear();
CALL tap.lives_ok('CALL partman.undo_partition_proc(''t.u_t'', ''t.u_t_plain'', ''{"batch_size": 2}'')', 'undo: resume with the flag cleared');
CALL tap.query_is('SELECT COUNT(*) FROM t.u_t_plain', '6', 'undo: all rows moved');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''u_t''', '0', 'undo: part_config row deleted');

-- the test hooks only work while the setting test_hooks is on (tests/tap/reset.sql turns it on); the flag is clear here
UPDATE partman.part_settings SET value = 'off' WHERE name = 'test_hooks';
CALL tap.query_is('SELECT partman._test_hooks_on()', '0', 'hooks: setting off');
SET @partman_test_threads_running = 100;
CALL partman._load_check(50, NULL, NULL, @r);
CALL tap.query_is('SELECT COALESCE(@r, ''null'')', 'null', 'hooks: threads_running variable ignored while off');
SET @partman_test_applier_queue = 900;
CALL partman._load_check(NULL, NULL, 500, @r);
CALL tap.query_is('SELECT COALESCE(@r, ''null'')', 'null', 'hooks: applier_queue variable ignored while off');
UPDATE partman.part_settings SET value = 'on' WHERE name = 'test_hooks';
CALL partman._load_check(50, NULL, NULL, @r);
CALL tap.query_is('SELECT COALESCE(@r, ''null'')', 'Threads_running 100 > 50', 'hooks: honoured again once the setting is on');
SET @partman_test_threads_running = NULL;
SET @partman_test_applier_queue = NULL;

CALL partman.throttle_clear();
CALL tap.finish();
