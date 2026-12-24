-- stage drain: a failure at either end must leave a table that a rerun can drain, and the message of a resume
-- without its staging table says what to do.
CALL tap.plan(15);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;

-- 1. the first batch fails (a trigger on pmax rows): no marker, and no staging table left behind
CREATE TABLE t.sf (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.sf', 'created_at', '1 day', '{"start_partition": "2026-11-10", "premake": 1}');
INSERT INTO t.sf VALUES (1, '2026-12-01'), (2, '2026-12-02');
CREATE TRIGGER t.sf_boom BEFORE DELETE ON t.sf FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'boom';
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.sf'', NULL, ''{"method": "stage", "allow_triggers": true}'')',
                   'boom', 'the first batch fails');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''sf''', '0', 'no marker');
CALL tap.hasnt_table('t', 'sf_pmax_stage', 'the empty staging table of the failed run is dropped');
DROP TRIGGER t.sf_boom;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.sf'', NULL, ''{"method": "stage"}'')', 'the rerun drains');
CALL tap.query_is('SELECT COUNT(*) FROM t.sf', '2', 'no row lost');

-- 2. the run fails after the staging table is dropped, before the marker is cleared
CREATE TABLE t.se (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_partition('t.se', 'created_at', '1 day', '{"start_partition": "2026-11-10", "premake": 1}');
INSERT INTO t.se VALUES (1, '2026-12-01'), (2, '2026-12-02');
DELIMITER $$
CREATE TRIGGER partman.fix_data_boom BEFORE UPDATE ON partman.part_config FOR EACH ROW
BEGIN
  IF NEW.partition_data_in_progress = 0 AND OLD.partition_data_in_progress = 1 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'partman: boom';
  END IF;
END$$
DELIMITER ;
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.se'', NULL, ''{"method": "stage"}'')', 'partman: ', 'the last update fails');
DROP TRIGGER partman.fix_data_boom;
CALL tap.hasnt_table('t', 'se_pmax_stage', 'the staging table is gone');
CALL tap.query_is('SELECT partition_data_in_progress FROM partman.part_config WHERE table_name = ''se''', '1', 'the marker is still set');
-- a table with rows under the staging name is not dropped
CREATE TABLE t.se_pmax_stage (x INT);
INSERT INTO t.se_pmax_stage VALUES (1);
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.se'', NULL, ''{"method": "stage"}'')', 'staging table has rows',
                   'refused while the staging name holds rows');
CALL tap.query_is('SELECT COUNT(*) FROM t.se_pmax_stage', '1', 'the rows are kept');
DROP TABLE t.se_pmax_stage;
CALL tap.lives_ok('CALL partman.partition_data_proc(''t.se'', NULL, ''{"method": "stage"}'')', 'the rerun finishes the drain');
CALL tap.query_is('SELECT CONCAT(partition_data_in_progress, ''/'', partition_data_position IS NULL) FROM partman.part_config WHERE table_name = ''se''',
                  '0/1', 'marker and position cleared');
CALL tap.query_is('SELECT COUNT(*) FROM t.se', '2', 'no row lost');

-- 3. a staging table missing in another phase stays an error that names the remedy
UPDATE partman.part_config SET partition_data_in_progress = 1, partition_data_position = JSON_OBJECT('mode', 'pmax',
  'method', 'stage', 'phase', 'in', 'stage', 't.se_pmax_stage', 'key', NULL, 'rows', 2, 'rows_in', 0) WHERE table_name = 'se';
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.se'', NULL, ''{"method": "stage"}'')', 'staging table not found',
                   'refused');
CALL tap.throws_ok('CALL partman.partition_data_proc(''t.se'', NULL, ''{"method": "stage"}'')', 'clear partition_data_position',
                   'the message says what to do');
UPDATE partman.part_config SET partition_data_in_progress = 0, partition_data_position = NULL WHERE table_name = 'se';

CALL tap.finish();
