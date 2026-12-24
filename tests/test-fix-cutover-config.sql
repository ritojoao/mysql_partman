-- part_config follows the live table even when a check after the RENAME fails: forward (a difference found by the
-- verification), rollback after an update and a delete on the partitioned table, and a rollback whose copy-back fails.
-- Plan: 27 assertions.
CALL tap.plan(27);
CALL tap.set_now('2026-11-10 12:00:00');
CALL tap.mysql_only_set('information_schema_stats_expiry = 0');
SET @partman_quiet = 1;

CREATE TABLE t.ev (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id));
INSERT INTO t.ev (created_at, v) VALUES ('2026-11-08 10:00:00', 1), ('2026-11-09 10:00:00', 2), ('2026-11-09 11:00:00', 3);
CREATE TABLE t.ev_new LIKE t.ev;
ALTER TABLE t.ev_new DROP PRIMARY KEY, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.ev_new', 'created_at', '1 day', '{"start_partition": "2026-11-08", "premake": 2}');
CALL partman.partition_data_proc('t.ev_new', 't.ev', NULL);
UPDATE t.ev_new SET v = 99 WHERE id = 2;

CALL tap.throws_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', ''{"pre_verify": false}'')', '^partman: verification failed after the swap', 'the difference is reported');
CALL tap.query_is('SELECT table_name FROM partman.part_config', 'ev', 'part_config names the live table');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.ev'', NULL, FALSE)', 'the live table is maintained');

UPDATE t.ev SET v = 50 WHERE id = 1;
DELETE FROM t.ev WHERE id = 3;
CALL tap.throws_ok('CALL partman.convert_cutover(''t.ev'', ''t.ev_new'', ''{"rollback": true}'')', '^partman: rollback done but the tables differ', 'rollback after an update and a delete reports them');
CALL tap.query_is('SELECT table_name FROM partman.part_config', 'ev_new', 'part_config names ev_new');
CALL tap.query_is('SELECT COUNT(*) FROM t.ev', '3', 'the plain table keeps the deleted row');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error'' AND message LIKE ''rollback failed after the RENAME%not copied back%''', '1', 'the log speaks of a rollback');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.ev_new'', NULL, FALSE)', 'ev_new is maintained');

-- the copy-back itself fails: a unique key that only the plain table has
CREATE TABLE t.u (id BIGINT NOT NULL AUTO_INCREMENT, created_at DATETIME NOT NULL, v INT NOT NULL, PRIMARY KEY (id), UNIQUE KEY uv (v));
INSERT INTO t.u (created_at, v) VALUES ('2026-11-08 10:00:00', 1);
CREATE TABLE t.u_new LIKE t.u;
ALTER TABLE t.u_new DROP PRIMARY KEY, DROP KEY uv, ADD PRIMARY KEY (id, created_at);
CALL partman.create_partition('t.u_new', 'created_at', '1 day', '{"start_partition": "2026-11-08", "premake": 2}');
CALL partman.partition_data_proc('t.u_new', 't.u', NULL);
CALL partman.convert_cutover('t.u', 't.u_new', NULL);
INSERT INTO t.u (created_at, v) VALUES ('2026-11-10 10:00:00', 1);
CALL tap.throws_ok('CALL partman.convert_cutover(''t.u'', ''t.u_new'', ''{"rollback": true}'')', 'Duplicate entry', 'the copy-back fails');
CALL tap.query_is('SELECT table_name FROM partman.part_config WHERE table_name LIKE ''u%''', 'u_new', 'part_config names u_new');
CALL tap.query_is('SELECT COUNT(*) FROM t.u_new', '2', 'u_new keeps every row');
CALL tap.query_is('SELECT COUNT(*) FROM t.u', '1', 'u is the plain table');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE status = ''error'' AND table_name = ''u_new'' AND message LIKE ''rollback failed after the RENAME%Duplicate entry%''', '1', 'logged as a rollback failure');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.u_new'', NULL, FALSE)', 'u_new is maintained');

-- a leftover row under the name of the plain table is refused before anything changes
CREATE TABLE t.s (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, v INT);
CALL partman.create_partition('t.s', 'id', '10', '{"premake": 2}');
ALTER TABLE t.s REMOVE PARTITIONING;
INSERT INTO t.s (v) VALUES (1), (2), (3);
CREATE TABLE t.s_new LIKE t.s;
CALL partman.create_partition('t.s_new', 'id', '10', '{"premake": 2}');
CALL partman.partition_data_proc('t.s_new', 't.s', NULL);
INSERT INTO t.s (v) VALUES (4), (5);
CALL tap.throws_ok('CALL partman.convert_cutover(''t.s'', ''t.s_new'', NULL)', '^partman: both names are in part_config', 'a leftover row is refused');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''s_old''', '0', 'before the swap');
CALL partman.config_cleanup('t.s');
CALL tap.lives_ok('CALL partman.convert_cutover(''t.s'', ''t.s_new'', NULL)', 'without it the cutover runs');
CALL tap.query_is('SELECT COUNT(*) FROM t.s', '5', 'with the tail');
CALL tap.throws_ok('CALL partman.convert_cutover(''t.s'', ''t.s_new'', NULL)', '^partman: already converted', 'and is done');
INSERT INTO partman.part_config (table_schema, table_name, control_column, control_type, partition_type, partition_interval)
SELECT table_schema, 's_new', control_column, control_type, partition_type, partition_interval FROM partman.part_config WHERE table_name = 's';
CALL tap.throws_ok('CALL partman.convert_cutover(''t.s'', ''t.s_new'', ''{"rollback": true}'')', '^partman: both names are in part_config', 'the rollback refuses it too');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''s_new''', '0', 'before the swap');

-- autocommit off: a ROLLBACK after a failed tail does not take the name back, the RENAME stays too
CREATE TABLE t.f (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, v INT);
INSERT INTO t.f (v) VALUES (1), (2);
CREATE TABLE t.f_new LIKE t.f;
CALL partman.create_partition('t.f_new', 'id', '10', '{"premake": 2}');
CALL partman.partition_data_proc('t.f_new', 't.f', NULL);
ALTER TABLE t.f_new ADD CONSTRAINT f_small CHECK (v < 100);
INSERT INTO t.f (v) VALUES (500);
DELIMITER $$
CREATE PROCEDURE t.f_cutover()
BEGIN
  DECLARE CONTINUE HANDLER FOR SQLEXCEPTION BEGIN END;
  CALL partman.convert_cutover('t.f', 't.f_new', NULL);
END$$
DELIMITER ;
SET autocommit = 0;
CALL t.f_cutover();
ROLLBACK;
SET autocommit = 1;
CALL tap.query_is('SELECT table_name FROM partman.part_config WHERE table_name IN (''f'', ''f_new'')', 'f', 'autocommit off: part_config names the live table');
CALL tap.throws_ok('CALL partman.convert_cutover(''t.f'', ''t.f_new'', NULL)', 'that call did not finish', 'the same call again says that the conversion did not finish');
CALL tap.lives_ok('CALL partman.convert_cutover(''t.f'', ''t.f_new'', ''{"rollback": true}'')', 'the rollback runs');

-- the same with option old_name in the first call only, and after the old table is gone
CREATE TABLE t.g (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, v INT);
INSERT INTO t.g (v) VALUES (1), (2);
CREATE TABLE t.g_new LIKE t.g;
CALL partman.create_partition('t.g_new', 'id', '10', '{"premake": 2}');
CALL partman.partition_data_proc('t.g_new', 't.g', NULL);
ALTER TABLE t.g_new ADD CONSTRAINT g_small CHECK (v < 100);
INSERT INTO t.g (v) VALUES (500);
CALL tap.throws_ok('CALL partman.convert_cutover(''t.g'', ''t.g_new'', ''{"old_name": "g_bak"}'')', '.', 'the tail fails with old_name');
CALL tap.throws_ok('CALL partman.convert_cutover(''t.g'', ''t.g_new'', NULL)', 'that call did not finish', 'a call without old_name says that it did not finish');
DROP TABLE t.g_bak;
CALL tap.throws_ok('CALL partman.convert_cutover(''t.g'', ''t.g_new'', NULL)', 'that call did not finish', 'also when the old table is gone');
CALL tap.finish();
