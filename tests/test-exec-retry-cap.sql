-- _exec and the lock settings: huge lock_retries, lock_retry_sleep and lock_wait_timeout are capped, and a failed
-- statement does not stay prepared in the session
CALL tap.plan(8);
CALL tap.set_now('2026-11-12 12:00:00');

CREATE TABLE t.caps (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.caps', 'created_at', 'time', '1 day', 1);
SET @id = (SELECT id FROM partman.part_config WHERE table_name = 'caps');
CALL tap.ok(@id IS NOT NULL, 'setup: table is managed');

-- a failure that is not a lock error ends at once, whatever the retry settings
UPDATE partman.part_config SET lock_retries = 0, lock_retry_sleep = 4000000000 WHERE id = @id;
SET @prepared_before = (SELECT VARIABLE_VALUE FROM performance_schema.global_status WHERE VARIABLE_NAME = 'Prepared_stmt_count');
CALL partman._exec(@id, 'cap', 'DROP TABLE t.cap_missing', FALSE, @ok, @msg);
CALL tap.`is`(@ok, '0', 'lock_retries 0, lock_retry_sleep 4000000000: the call returns with p_ok 0');
CALL tap.log_count_is('t.caps', 'cap', 'error', 1, 'one error row, no retry row');
CALL tap.log_count_is('t.caps', 'cap', 'retry', 0, 'no retry row');
SET @prepared_after = (SELECT VARIABLE_VALUE FROM performance_schema.global_status WHERE VARIABLE_NAME = 'Prepared_stmt_count');
CALL tap.ok(@prepared_after <= @prepared_before, 'a failed statement is deallocated: Prepared_stmt_count does not grow');

-- a success still works after a failure
CALL partman._exec(@id, 'cap', 'DO 1', FALSE, @ok, @msg);
CALL tap.`is`(@ok, '1', 'success after a failure: p_ok is 1');

-- lock_wait_timeout far above 3600: maintenance and config_cleanup still run
UPDATE partman.part_config SET lock_wait_timeout = 4000000000 WHERE id = @id;
CALL partman.run_maintenance();
CALL tap.log_count_is('t.caps', 'cap', 'error', 1, 'run_maintenance with lock_wait_timeout 4000000000 runs: no new error row');
CALL partman.config_cleanup('t.caps');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE id = @id', '0', 'config_cleanup with lock_wait_timeout 4000000000 runs');

DROP TABLE t.caps;
DELETE FROM partman.part_log WHERE action = 'cap';
CALL tap.finish();
