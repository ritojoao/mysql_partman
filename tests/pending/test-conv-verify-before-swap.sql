-- PENDING: no pre-swap verification routine
-- Source: gaps-tools-issues.md Top 15 item 5 (row count and checksum before and after the swap, pg_partman issue
-- #665) and section B; docs/migrate_to_partman.md checks only with a hand-written COUNT(*) after the swap.
-- Nothing in partman verifies a copy today. The proposed routine, not implemented:
--   CALL partman.convert_verify(p_source, p_new, p_options)
--     p_source   'schema.table' the plain table being converted (the one that will become <t>_old)
--     p_new      'schema.table' the partitioned table being filled (<t>_new)
--     p_options  JSON, all optional: {"checksum": true, "key": "id", "from": <key>, "to": <key>, "batch_size": 5000}
-- Expected result, a result set of one row per check, plus an error when the tables cannot be compared:
--   check            status   detail
--   row_count        ok       'source 600, new 600'               ("mismatch" with both numbers when they differ)
--   key_range        ok       'min 1, max 600 on both sides'
--   checksum         ok       'crc over 600 rows equal'           (per key range, so it can run in short transactions;
--                                                                 "mismatch" names the first key range that differs)
--   missing_in_new   ok       '0 rows'                            (rows of source with no counterpart, by primary key)
--   extra_in_new     ok       '0 rows'
-- Rules: it reads only, takes no table lock beyond a consistent read, logs one row in part_log (action 'convert_verify'),
-- does not change part_config, and refuses ("partman: ...") when p_new is not managed or the columns differ.
-- The test below fails today with error 1305 (PROCEDURE partman.convert_verify does not exist). Run by hand:
--   mysql ... < tests/pending/test-conv-verify-before-swap.sql   (not part of tests/run.sh)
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
