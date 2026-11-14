-- convert_cutover with rollback: after the conversion (and rows written to the partitioned table meanwhile) the
-- call convert_cutover(t, t_new, {"rollback": true}) swaps the names back in one RENAME, copies the rows written
-- since to the plain table (raising its counter first), and names the part_config row t_new again, so maintenance
-- and config_cleanup(t_new) work (the hand-made rollback of tests/test-conv-rollback.sql needed UPDATE part_config first).
-- Plan: 23 assertions.
CALL tap.plan(23);
CALL tap.set_now('2026-11-10 12:00:00');
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');
SET @partman_quiet = 1;

CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id), KEY ix_v (v));
INSERT INTO t.ev (created_at, v) VALUES ('2026-11-08 10:00:00', 1), ('2026-11-09 10:00:00', 2), ('2026-11-09 11:00:00', 3);
CREATE TABLE t.ev_new LIKE t.ev;
ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.ev_new', 'created_at', '1 day', '{"start_partition": "2026-11-08", "premake": 2}');
CALL partman.partition_data_proc('t.ev_new', 't.ev', NULL);
CALL partman.convert_cutover('t.ev', 't.ev_new', NULL);
CALL tap.query_is('SELECT table_name FROM partman.part_config', 'ev', 'setup: converted, part_config names ev');
INSERT INTO t.ev (created_at, v) VALUES ('2026-11-10 13:00:00', 4), ('2026-11-10 14:00:00', 5);
SET @maxid = (SELECT MAX(id) FROM t.ev);
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '5', 'setup: two rows written to the partitioned table after the swap');

-- a dry run changes nothing
CALL tap.lives_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', ''{"rollback": true, "dry_run": true}'')', 'rollback, dry run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE action = ''rename'' AND statement = ''RENAME TABLE `t`.`ev` TO `t`.`ev_new`, `t`.`ev_old` TO `t`.`ev`''', '1', 'the dry run shows the inverse RENAME');
CALL tap.query_is('SELECT COUNT(*) > 0 FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev'' AND PARTITION_NAME IS NOT NULL', '1', 'after the dry run ev is still partitioned');

-- the rollback
CALL tap.lives_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', ''{"rollback": true}'')', 'rollback');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev'' AND PARTITION_NAME IS NOT NULL', '0', 'ev is the plain table again');
CALL tap.query_is('SELECT COUNT(*) > 4 FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_new'' AND PARTITION_NAME IS NOT NULL', '1', 'ev_new is the partitioned one');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_old''', '0', 'no ev_old');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '5', 'ev has every row, the two written after the swap copied back');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '5', 'ev_new has them too');
CALL tap.query_is('SELECT AUTO_INCREMENT >= @maxid + 1000 FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev''', '1', 'the counter of the plain table is beyond every id of the partitioned one');
CALL tap.query_is('SELECT table_name FROM partman.part_config', 'ev_new', 'part_config names ev_new again');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.ev_new'', NULL, FALSE)', 'maintenance runs on ev_new');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error''', '0', 'no error in part_log (no "unexpected layout")');
CALL tap.query_is('SELECT COUNT(*) FROM partman.status WHERE table_name = ''ev_new''', '1', 'the status view lists ev_new');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''convert_cutover'' AND message LIKE ''rolled back:%''', '1', 'the rollback is logged');

-- a second rollback has nothing to undo
CALL tap.throws_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', ''{"rollback": true}'')', '^partman: t.ev is not a partitioned table', 'a second rollback is refused');

-- the guide's call now works, and the converted table can be converted again
CALL tap.lives_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', NULL)', 'the conversion can be done again');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '5', 'ev has every row');
CALL tap.query_is('SELECT table_name FROM partman.part_config', 'ev', 'part_config names ev');
CALL tap.lives_ok('CALL partman.config_cleanup(''t.ev'')', 'config_cleanup with the final name');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config', '0', 'nothing managed');

CALL tap.finish();
