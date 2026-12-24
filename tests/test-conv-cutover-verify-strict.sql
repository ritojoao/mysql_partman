-- convert_cutover verifies with convert_verify strict. Before the swap (pre_verify, default on) a copy that differs from the
-- source below the watermark stops the call with every name, the counter and part_config as they were. With pre_verify
-- off the same difference is found after the swap: the call raises, the names stay swapped, part_config names the live
-- table, and the rollback call restores everything. convert_verify with strict off only returns the difference, and
-- with where compares the part up to D-1.
-- Plan: 22 assertions.
CALL tap.plan(22);
CALL tap.set_now('2026-11-10 12:00:00');
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');
SET @partman_quiet = 1;

CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id));
INSERT INTO t.ev (created_at, v) VALUES ('2026-11-08 10:00:00', 1), ('2026-11-08 11:00:00', 2), ('2026-11-09 10:00:00', 3),
  ('2026-11-09 11:00:00', 4), ('2026-11-09 12:00:00', 5);
CREATE TABLE t.ev_new LIKE t.ev;
ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.ev_new', 'created_at', '1 day', '{"start_partition": "2026-11-08", "premake": 2}');
CALL partman.partition_data_proc('t.ev_new', 't.ev', NULL);
INSERT INTO t.ev (created_at, v) VALUES ('2026-11-10 08:00:00', 6);
SET @counter_new = (SELECT AUTO_INCREMENT FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'ev_new');

-- a value changed in the copy
UPDATE t.ev_new SET v = 99 WHERE id = 2;

-- convert_verify: strict off returns the difference, strict on raises, where limits the comparison
CALL tap.lives_ok('CALL partman.convert_verify(''t.ev'', ''t.ev_new'', ''{"strict": false, "where": "created_at < ''''2026-11-10''''"}'')', 'strict off: no error');
CALL tap.query_is('SELECT CONCAT(rows_source, ''/'', rows_new, ''/'', ok) FROM partman.partman_result', '5/5/0', 'the result says 5 rows each side and ok = 0');
CALL tap.query_is('SELECT checksum_source <> checksum_new FROM partman.partman_result', '1', 'the checksums differ');
CALL tap.throws_ok('CALL partman.convert_verify(''t.ev'', ''t.ev_new'', ''{"where": "created_at < ''''2026-11-10''''"}'')', '^partman: verification failed: checksum', 'strict (default): raises');
CALL tap.lives_ok('CALL partman.convert_verify(''t.ev'', ''t.ev_new'', ''{"where": "id <> 2 AND id < 6"}'')', 'where leaves out the changed row: equal');
CALL tap.lives_ok('CALL partman.convert_verify(''t.ev'', ''t.ev_new'', ''{"checksum_columns": ["id", "created_at"], "where": "id < 6"}'')', 'a checksum over the columns that did not change: equal');
CALL tap.query_is('SELECT ok FROM partman.partman_result', '1', 'ok = 1');
CALL tap.lives_ok('CALL partman.convert_verify(''t.ev'', ''t.ev_new'', ''{"checksum": false, "where": "id < 6"}'')', 'count only');
CALL tap.query_is('SELECT checksum_source IS NULL AND checksum_new IS NULL FROM partman.partman_result', '1', 'no checksum in the result');
CALL tap.throws_ok('CALL partman.convert_verify(''t.ev'', ''t.ev_new'', ''{"checksum_columns": ["nope"]}'')', '^partman: checksum column not found: nope', 'unknown checksum column');

-- 1. the pre-swap verification stops the call, nothing changed
CALL tap.throws_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', NULL)', '^partman: verification failed before the swap', 'the cutover is refused before the swap');
CALL tap.query_is('SELECT COUNT(*) > 4 FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_new'' AND PARTITION_NAME IS NOT NULL', '1', 'ev_new is still the partitioned one');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_old''', '0', 'no ev_old');
CALL tap.query_is('SELECT AUTO_INCREMENT = @counter_new FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_new''', '1', 'the counter was not raised');
CALL tap.query_is('SELECT table_name FROM partman.part_config', 'ev_new', 'part_config still names ev_new');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''convert_cutover'' AND status = ''error'' AND message LIKE ''failed, no name changed%''', '1', 'the failure is logged');
CALL tap.query_is('SELECT GET_LOCK(''partman.maintenance'', 0)', '1', 'the maintenance lock was released');
DO RELEASE_LOCK('partman.maintenance');

-- 2. pre_verify off: the difference is found after the swap
CALL tap.throws_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', ''{"pre_verify": false}'')', '^partman: verification failed after the swap', 'pre_verify off: found after the swap');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_old', '6', 'ev_old holds the original rows (the names are swapped)');
CALL tap.query_is('SELECT table_name FROM partman.part_config', 'ev', 'part_config follows the swap, the live table stays managed');

-- the rollback restores the names; the changed value is the copy's, so the repair is to refill it
CALL tap.lives_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', ''{"rollback": true, "copy_back": false}'')', 'rollback after a failed cutover');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev'' AND PARTITION_NAME IS NOT NULL', '0', 'ev is the plain table again');

CALL tap.finish();
