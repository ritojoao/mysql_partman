-- _exec and _log called directly: ok, dry_run and error rows, no retry for other errors, OUT values reset,
-- unknown config id, run id, NULL statement and message, log time follows the session clock
CALL tap.plan(31);
CALL tap.set_now('2026-11-10 12:00:00');

CREATE TABLE t.events (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 1);
SET @id = (SELECT id FROM partman.part_config WHERE table_name = 'events');
CALL tap.ok(@id IS NOT NULL, 'setup: table is managed');

-- success
CALL partman._exec(@id, 'cov', 'DO 1', FALSE, @ok, @msg);
CALL tap.`is`(@ok, '1', 'success: p_ok is 1');
CALL tap.ok(@msg IS NULL, 'success: no message');
CALL tap.log_count_is('t.events', 'cov', 'ok', 1, 'success: one ok row, against the table');
CALL tap.query_is('SELECT statement FROM partman.part_log WHERE action = ''cov'' AND status = ''ok''', 'DO 1', 'success: statement kept');
CALL tap.query_is('SELECT message IS NULL FROM partman.part_log WHERE action = ''cov'' AND status = ''ok''', '1', 'success: row has no message');
CALL tap.query_is('SELECT logged_at FROM partman.part_log WHERE action = ''cov'' AND status = ''ok''', '2026-11-10 12:00:00.000', 'success: logged_at follows the session clock');

-- dry run: logged, never executed
CALL partman._exec(@id, 'cov', 'DROP TABLE t.never_run', TRUE, @ok, @msg);
CALL tap.`is`(@ok, '1', 'dry run: p_ok is 1');
CALL tap.log_count_is('t.events', 'cov', 'dry_run', 1, 'dry run: one dry_run row');
CALL tap.query_is('SELECT statement FROM partman.part_log WHERE action = ''cov'' AND status = ''dry_run''', 'DROP TABLE t.never_run', 'dry run: statement kept');
CALL tap.log_count_is('t.events', 'cov', 'error', 0, 'dry run: nothing ran, so no error');

-- an error that is not a lock timeout or deadlock: one attempt, no retry
CALL partman._exec(@id, 'cov', 'DROP TABLE t.nope_cov', FALSE, @ok, @msg);
CALL tap.`is`(@ok, '0', 'error: p_ok is 0');
CALL tap.matches(@msg, 'Unknown table', 'error: the server message comes back in p_msg');
CALL tap.log_count_is('t.events', 'cov', 'error', 1, 'error: one error row');
SET @m = (SELECT message FROM partman.part_log WHERE action = 'cov' AND status = 'error' ORDER BY id DESC LIMIT 1);
CALL tap.matches(@m, '^attempt 1, errno 1051: Unknown table', 'error: logged with attempt and errno');
CALL tap.log_count_is('t.events', 'cov', 'retry', 0, 'error: not retried');

-- a statement that does not parse
CALL partman._exec(@id, 'cov', 'SELEC 1', FALSE, @ok, @msg);
CALL tap.`is`(@ok, '0', 'syntax error: p_ok is 0');
SET @m = (SELECT message FROM partman.part_log WHERE action = 'cov' AND status = 'error' ORDER BY id DESC LIMIT 1);
CALL tap.matches(@m, '^attempt 1, errno 1064: ', 'syntax error: logged with errno 1064');
CALL tap.log_count_is('t.events', 'cov', 'error', 2, 'syntax error: second error row');

-- OUT values are reset by the next call
CALL partman._exec(@id, 'cov', 'DO 1', FALSE, @ok, @msg);
CALL tap.`is`(@ok, '1', 'after an error: p_ok is back to 1');
CALL tap.ok(@msg IS NULL, 'after an error: p_msg is cleared');

-- p_msg is NULL after every successful call, dry run or real
CALL partman._exec(@id, 'cov', 'DO 1', TRUE, @ok, @msg);
CALL tap.ok(@ok = 1 AND @msg IS NULL, 'dry run: p_ok is 1 and p_msg is NULL');
CALL partman._exec(@id, 'cov', 'DO 1', FALSE, @ok, @msg);
CALL tap.ok(@ok = 1 AND @msg IS NULL, 'real call: p_ok is 1 and p_msg is NULL');

-- config id that is not in part_config: runs with the default retry settings, row has no table name
CALL partman._exec(999999, 'cov', 'DO 1', FALSE, @ok, @msg);
CALL tap.`is`(@ok, '1', 'unknown config id: statement runs');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE config_id = 999999 AND status = ''ok'' AND table_schema IS NULL AND table_name IS NULL', '1',
                  'unknown config id: row logged without schema and table');

-- run id comes from @partman_run_id
SET @partman_run_id = 42;
CALL partman._exec(@id, 'cov', 'DO 1', FALSE, @ok, @msg);
SET @partman_run_id = NULL;
CALL tap.query_is('SELECT run_id FROM partman.part_log WHERE action = ''cov'' ORDER BY id DESC LIMIT 1', '42', 'run id: written from @partman_run_id');
CALL partman._exec(@id, 'cov', 'DO 1', FALSE, @ok, @msg);
CALL tap.query_is('SELECT run_id IS NULL FROM partman.part_log WHERE action = ''cov'' ORDER BY id DESC LIMIT 1', '1', 'run id: NULL when no run is active');

-- _log directly
CALL partman._log(@id, 'cov_log', 'alert', 'a statement', 'a message');
CALL tap.query_is('SELECT CONCAT_WS(''|'', table_schema, table_name, status, statement, message) FROM partman.part_log WHERE action = ''cov_log''',
                  't|events|alert|a statement|a message', '_log: every column filled from the arguments and the config row');
CALL partman._log(@id, 'cov_log2', 'skip', NULL, NULL);
CALL tap.query_is('SELECT statement IS NULL AND message IS NULL FROM partman.part_log WHERE action = ''cov_log2''', '1', '_log: NULL statement and message kept as NULL');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''cov_log2'' AND status = ''skip''', '1', '_log: status kept');

-- _fail with a NULL message raises the fallback text, not a NULL MESSAGE_TEXT error
CALL tap.throws_ok('CALL partman._fail(NULL)', '^partman: unspecified error$', '_fail: NULL message raises partman: unspecified error');

-- clean up
CALL partman.config_cleanup('t.events');
DROP TABLE t.events;
DELETE FROM partman.part_log WHERE action IN ('cov', 'cov_log', 'cov_log2');
CALL tap.finish();
