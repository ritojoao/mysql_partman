-- convert_cutover with dry_run: validates, returns the plan and the statements, and changes nothing: not a name, not the
-- counter, not part_config, not a row. Only part_log gets dry_run rows. The same checks run as in a real call, so a
-- refusal also happens in a dry run.
-- Plan: 16 assertions.
CALL tap.plan(16);
CALL tap.set_now('2026-11-10 12:00:00');
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');
SET @partman_quiet = 1;

CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id));
INSERT INTO t.ev (created_at, v) VALUES ('2026-11-08 10:00:00', 1), ('2026-11-09 10:00:00', 2), ('2026-11-09 11:00:00', 3);
CREATE TABLE t.ev_new LIKE t.ev;
ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.ev_new', 'created_at', '1 day', '{"start_partition": "2026-11-08", "premake": 2}');
CALL partman.partition_data_proc('t.ev_new', 't.ev', NULL);
INSERT INTO t.ev (created_at, v) VALUES ('2026-11-10 08:00:00', 4);
SET @counter_new = (SELECT AUTO_INCREMENT FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'ev_new');
SET @logs = (SELECT COUNT(*) FROM partman.part_log WHERE status <> 'dry_run');

CALL tap.lives_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', ''{"dry_run": true}'')', 'dry run');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE action = ''rename'' AND statement = ''RENAME TABLE `t`.`ev` TO `t`.`ev_old`, `t`.`ev_new` TO `t`.`ev`''', '1',
                  'the plan holds the RENAME statement');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE action = ''auto_increment'' AND statement LIKE ''ALTER TABLE `t`.`ev_new` AUTO_INCREMENT = %''', '1', 'the plan holds the counter statement');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE action IN (''validate'', ''pre_verify'', ''tail'', ''verify'', ''config'')', '5', 'the plan lists validation, pre-verify, tail, verify and config');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev'' AND PARTITION_NAME IS NOT NULL', '0', 'ev is still the plain table');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME IN (''ev_old'', ''ev_new'')', '1', 'ev_new still there, no ev_old');
CALL tap.query_is('SELECT AUTO_INCREMENT = @counter_new FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''ev_new''', '1', 'the counter is as it was');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev_new', '3', 'no row moved');
CALL tap.query_is('SELECT table_name FROM partman.part_config', 'ev_new', 'part_config still names ev_new');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status <> ''dry_run''', CAST(@logs AS CHAR), 'part_log got no row but dry_run ones');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''convert_cutover'' AND status = ''dry_run'' AND statement LIKE ''RENAME TABLE%''', '1', 'the RENAME is logged as dry_run');
CALL tap.query_is('SELECT GET_LOCK(''partman.maintenance'', 0)', '1', 'a dry run held no lock');
DO RELEASE_LOCK('partman.maintenance');

-- it checks as a real call does
CALL tap.throws_ok('CALL partman.convert_cutover(''t.ev'', ''t.nope'', ''{"dry_run": true}'')', '^partman: not managed: t.nope', 'dry run of a table that is not managed is refused');
CALL tap.throws_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', ''{"dry_run": true, "nonsense": 1}'')', '^partman: unknown option nonsense', 'unknown option');

-- the real call after the dry run
CALL tap.lives_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', NULL)', 'the real call after the dry run');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '4', 'ev has every row');

CALL tap.finish();
