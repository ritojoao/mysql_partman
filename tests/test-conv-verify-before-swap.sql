-- convert_verify: row count and checksum of the plain table against the partitioned copy, before the swap
-- (gaps-tools-issues.md Top 15 item 5, pg_partman issue #665). Pins: the call runs on a complete copy, logs one
-- convert_verify row (ok or error), names the check that fails ("verification failed: row_count" or ": checksum", the
-- checksum finds a changed value although the counts agree), and refuses the same table twice and a missing table.
-- Plan: 8 assertions.
CALL tap.plan(8);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.digits (d INT NOT NULL PRIMARY KEY);
INSERT INTO t.digits VALUES (0), (1), (2), (3), (4), (5), (6), (7), (8), (9);
CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id));
INSERT INTO t.ev (created_at, v)
  SELECT TIMESTAMP('2026-11-01 00:00:00') + INTERVAL (n DIV 30) DAY + INTERVAL (n MOD 30) HOUR, n
    FROM (SELECT a.d + 10 * b.d + 100 * c.d AS n FROM t.digits a, t.digits b, t.digits c WHERE c.d < 6) x ORDER BY n;
CREATE TABLE t.ev_new LIKE t.ev;
ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.ev_new', 'created_at', '1 day', '{"start_partition": "2026-11-01", "premake": 4}');
CALL partman.partition_data_proc('t.ev_new', 't.ev', NULL);

-- a complete copy verifies
CALL tap.lives_ok('CALL partman.convert_verify(''t.ev'', ''t.ev_new'', NULL)', 'convert_verify exists and runs on a complete copy');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''convert_verify'' AND status = ''ok''', '1', 'it logs one ok row');

-- a lost row is found: 1 row missing from the new table
DELETE FROM t.ev_new WHERE id = 123;
CALL tap.throws_ok('CALL partman.convert_verify(''t.ev'', ''t.ev_new'', ''{"checksum": true}'')', '^partman: verification failed: row_count',
                   'a missing row fails the verification and names the check');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''convert_verify'' AND status = ''error''', '1', 'the failure is logged');

-- a changed value is found by the checksum although the counts agree
INSERT INTO t.ev_new SELECT id, created_at, v FROM t.ev WHERE id = 123;
UPDATE t.ev_new SET v = v + 1 WHERE id = 200;
CALL tap.throws_ok('CALL partman.convert_verify(''t.ev'', ''t.ev_new'', ''{"checksum": true}'')', '^partman: verification failed: checksum',
                   'same count, one value changed: the checksum check fails');
UPDATE t.ev_new SET v = v - 1 WHERE id = 200;
CALL tap.lives_ok('CALL partman.convert_verify(''t.ev'', ''t.ev_new'', ''{"checksum": true}'')', 'repaired: verification passes again');

-- refusals
CALL tap.throws_ok('CALL partman.convert_verify(''t.ev'', ''t.ev'', NULL)', '^partman: ', 'the same table twice');
CALL tap.throws_ok('CALL partman.convert_verify(''t.ev'', ''t.nope'', NULL)', '^partman: ', 'a missing table');

CALL tap.finish();
