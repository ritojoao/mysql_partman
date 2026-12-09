-- Huge-table conversion: the manual rollback after the swap (docs/migrate_to_partman.md: RENAME TABLE back, then
-- config_cleanup). After the swap and step 5 (part_config names the final table) the row is named ev, the inverse RENAME
-- makes ev a plain table again, and the row then describes a table that is not partitioned: maintenance reports it as
-- an "unexpected layout" error and changes nothing. config_cleanup has to be called with the name the row holds
-- (ev), or the row is moved back to ev_new and config_cleanup is called for ev_new. Rows written to the partitioned
-- table after the swap stay in it until copied back.
-- Plan: 24 assertions.
CALL tap.plan(24);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id), KEY ix_v (v));
INSERT INTO t.ev (created_at, v) VALUES ('2026-11-08 10:00:00', 1), ('2026-11-09 10:00:00', 2), ('2026-11-09 11:00:00', 3);
CREATE TABLE t.ev_new LIKE t.ev;
ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.ev_new', 'created_at', '1 day', '{"start_partition": "2026-11-08", "premake": 2}');
CALL partman.partition_data_proc('t.ev_new', 't.ev', NULL);
SET @wm = (SELECT MAX(id) FROM t.ev_new);

-- the swap and step 5
RENAME TABLE t.ev TO t.ev_old, t.ev_new TO t.ev;
INSERT INTO t.ev SELECT * FROM t.ev_old WHERE id > @wm;
UPDATE partman.part_config SET table_name = 'ev' WHERE table_schema = 't' AND table_name = 'ev_new';
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '3', 'setup: swapped, the new table is ev');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.ev'', NULL, FALSE)', 'setup: maintenance runs on ev');
SET @errors0 = (SELECT COUNT(*) FROM partman.part_log WHERE status = 'error');
CALL tap.query_is('SELECT @errors0', '0', 'setup: no error logged so far');

-- two rows written to the new table after the swap
INSERT INTO t.ev (created_at, v) VALUES ('2026-11-10 13:00:00', 4), ('2026-11-10 14:00:00', 5);

-- the rollback: the inverse RENAME
CALL tap.lives_ok('RENAME TABLE t.ev TO t.ev_new, t.ev_old TO t.ev', 'the inverse RENAME works');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev'' AND PARTITION_NAME IS NOT NULL', '0',
                  'ev is the plain table again');
CALL tap.query_is('SELECT COUNT(*) > 4 FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_new'' AND PARTITION_NAME IS NOT NULL', '1',
                  'ev_new is the partitioned one');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '3', 'ev has its original rows');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '5', 'the rows written after the swap are in ev_new only');
INSERT INTO t.ev SELECT * FROM t.ev_new WHERE id > (SELECT MAX(id) FROM t.ev);
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '5', 'copied back by hand: ev has every row');

-- part_config still says ev: it describes a plain table now
CALL tap.query_is('SELECT table_name FROM partman.part_config', 'ev', 'the row is still named ev');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.ev'', NULL, FALSE)', 'maintenance on the stale row does not raise');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error'' AND message LIKE ''unexpected layout%''', '1',
                  'it logs an unexpected layout error');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev'' AND PARTITION_NAME IS NOT NULL', '0',
                  'and does not touch the plain table');

-- the call written in the guide names ev_new: not managed while the row is named ev
CALL tap.throws_ok('CALL partman.config_cleanup(''t.ev_new'')', '^partman: not managed: t.ev_new', 'config_cleanup(ev_new) with the row named ev: not managed');

-- path A: move the row back to ev_new, then the guide's call works
UPDATE partman.part_config SET table_name = 'ev_new' WHERE table_schema = 't' AND table_name = 'ev';
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.ev_new'', NULL, FALSE)', 'path A: maintenance runs on ev_new');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error'' AND message LIKE ''unexpected layout%''', '1', 'path A: no new error');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status WHERE table_name = ''ev_new''', '1', 'path A: the status view lists ev_new');
CALL tap.lives_ok('CALL partman.config_cleanup(''t.ev_new'')', 'config_cleanup(ev_new)');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config', '0', 'nothing managed');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '5', 'config_cleanup left the data of ev_new');

-- everything consistent: maintenance does not log new errors, the partitioned table can be adopted again
CALL tap.lives_ok('CALL partman.run_maintenance()', 'maintenance with nothing managed');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error''', '1', 'no error beyond the stale one');
CALL tap.lives_ok('CALL partman.create_partition(''t.ev_new'', ''created_at'', ''1 day'', ''{"premake": 2}'')', 'ev_new can be adopted again');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE table_name = ''ev_new''', '1', 'managed again');

CALL tap.finish();
