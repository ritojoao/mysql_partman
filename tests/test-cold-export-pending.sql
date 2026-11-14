-- cold tier: export_pending. Only archive tables without a verified manifest row are exported; tables that only look
-- like archives (same name prefix, other structure, a view, another schema) are ignored; the setting of each table
-- (export_target, export_format) is honoured; NULL = every table with an export_target; a failing table does not
-- stop the next one; a failed row is replaced on the next call; nothing is dropped.
CALL tap.plan(51);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
TRUNCATE partman.part_export;
SET SESSION group_concat_max_len = 1000000;

SET @dir = COALESCE(NULLIF(@@secure_file_priv, ''), '/tmp/');
SET @dir = IF(RIGHT(@dir, 1) = '/', @dir, CONCAT(@dir, '/'));
SET @u = SUBSTRING(REPLACE(UUID(), '-', ''), 1, 10);
SET @pe = CONCAT('mpmcold_e', @u);
SET @pl = CONCAT('mpmcold_l', @u);
SET @pp = CONCAT('mpmcold_p', @u);

CREATE TABLE t.events (id BIGINT NOT NULL, created_at DATETIME NOT NULL, note VARCHAR(20), PRIMARY KEY (id, created_at));
CREATE TABLE t.logs   (id BIGINT NOT NULL, created_at DATETIME NOT NULL, note VARCHAR(20), PRIMARY KEY (id, created_at));
CREATE TABLE t.plain  (id BIGINT NOT NULL, created_at DATETIME NOT NULL, note VARCHAR(20), PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 5);
CALL partman.create_parent('t.logs', 'created_at', 'time', '1 day', 5);
CALL partman.create_parent('t.plain', 'created_at', 'time', '1 day', 5);
INSERT INTO t.events VALUES (1, '2026-11-10 08:00:00', 'a'), (2, '2026-11-10 09:00:00', NULL), (3, '2026-11-11 08:00:00', 'c'),
                            (4, '2026-11-12 08:00:00', 'd'), (5, '2026-11-13 08:00:00', 'e'), (6, '2026-11-13 09:00:00', 'f'),
                            (7, '2026-11-12 09:00:00', 'g'), (8, '2026-11-14 08:00:00', 'h'), (9, '2026-11-15 08:00:00', 'i');
INSERT INTO t.logs   VALUES (1, '2026-11-10 08:00:00', 'l1'), (2, '2026-11-11 08:00:00', 'l2'), (3, '2026-11-12 08:00:00', 'l3'),
                            (4, '2026-11-14 08:00:00', 'l4');
INSERT INTO t.plain  VALUES (1, '2026-11-10 08:00:00', 'p1');

-- archive table of a partition as retention builds it: a plain copy of the table holding the partition rows
DELIMITER $$
CREATE PROCEDURE t.mk_archive(IN p_table VARCHAR(64), IN p_part VARCHAR(64))
BEGIN
  SET @q = CONCAT('CREATE TABLE t.', p_table, '_', p_part, ' LIKE t.', p_table);
  PREPARE s FROM @q; EXECUTE s; DEALLOCATE PREPARE s;
  SET @q = CONCAT('ALTER TABLE t.', p_table, '_', p_part, ' REMOVE PARTITIONING');
  PREPARE s FROM @q; EXECUTE s; DEALLOCATE PREPARE s;
  SET @q = CONCAT('INSERT INTO t.', p_table, '_', p_part, ' SELECT * FROM t.', p_table, ' PARTITION (', p_part, ')');
  PREPARE s FROM @q; EXECUTE s; DEALLOCATE PREPARE s;
END$$
DELIMITER ;

CALL t.mk_archive('events', 'p20261110');
CALL t.mk_archive('events', 'p20261111');
CALL t.mk_archive('logs', 'p20261110');
CALL t.mk_archive('logs', 'p20261111');
CALL t.mk_archive('plain', 'p20261110');
-- look-alikes that are not archives of t.events
CREATE TABLE t.events_notes (x INT);
CREATE TABLE t.events_p20261110_old (x INT);
CREATE VIEW t.events_v AS SELECT * FROM t.events;
CREATE TABLE t.events2_p20261110 LIKE t.events;
ALTER TABLE t.events2_p20261110 REMOVE PARTITIONING;
INSERT INTO t.events2_p20261110 VALUES (99, '2026-11-10 10:00:00', 'other');
CREATE TABLE t_archive.events_p20261110 LIKE t.events;
ALTER TABLE t_archive.events_p20261110 REMOVE PARTITIONING;
INSERT INTO t_archive.events_p20261110 VALUES (98, '2026-11-10 10:00:00', 'other schema');

SET @n_arch = (SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA IN ('t', 't_archive'));
UPDATE partman.part_config SET export_target = CONCAT('file://', @dir, @pe) WHERE table_name = 'events';
UPDATE partman.part_config SET export_target = CONCAT('file://', @dir, @pl), export_format = 'text' WHERE table_name = 'logs';
-- t.plain has no export_target

-- ---- NULL: every table with an export_target ----------------------------------------------------------
CALL tap.lives_ok('CALL partman.export_pending(NULL)', 'export_pending(NULL)');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '4', 'result: four exports (two tables, two archives each)');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE action = ''export'' AND message = ''verified''', '4', 'result: all verified');
CALL tap.query_is('SELECT GROUP_CONCAT(CONCAT(parent_table, '':'', partition_name, '':'', format, '':'', status) ORDER BY id) FROM partman.part_export',
                  'events:p20261110:csv:verified,events:p20261111:csv:verified,logs:p20261110:text:verified,logs:p20261111:text:verified',
                  'manifest: the archives of events (csv) and logs (text), none for plain, none for the look-alikes');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export WHERE rows_table = rows_exported AND archive_table IS NOT NULL AND error IS NULL', '4',
                  'manifest: equal counts, archive table named, no error');
CALL tap.query_is('SELECT GROUP_CONCAT(archive_table ORDER BY id) FROM partman.part_export',
                  'events_p20261110,events_p20261111,logs_p20261110,logs_p20261111', 'manifest: the archive table names');
SET @file = CONCAT(@dir, @pe, '_p20261110.csv');
SET @want = CONCAT('1,"2026-11-10 08:00:00","a"', CHAR(10), '2,"2026-11-10 09:00:00",\\N', CHAR(10));
CALL tap.query_is('SELECT LOAD_FILE(@file) = @want', '1', 'events p20261110: csv file with the archive rows');
CALL tap.query_is('SELECT LOAD_FILE(CONCAT(@dir, @pe, ''_p20261111.csv'')) = CONCAT(''3,"2026-11-11 08:00:00","c"'', CHAR(10))', '1',
                  'events p20261111: csv file');
CALL tap.query_is('SELECT LOAD_FILE(CONCAT(@dir, @pl, ''_p20261110.txt'')) = CONCAT(''1'', CHAR(9), ''2026-11-10 08:00:00'', CHAR(9), ''l1'', CHAR(10))', '1',
                  'logs p20261110: text file under the logs target');
CALL tap.query_is('SELECT LOAD_FILE(CONCAT(@dir, @pl, ''_p20261110.csv'')) IS NULL AND LOAD_FILE(CONCAT(@dir, @pe, ''_p20261110.txt'')) IS NULL', '1',
                  'each table wrote only its own format and prefix');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export WHERE parent_table = ''plain''', '0', 'plain has no export_target: nothing exported');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export WHERE partition_name NOT IN (''p20261110'', ''p20261111'')', '0',
                  'look-alike tables (other structure, view, other prefix, other schema) were not exported');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA IN (''t'', ''t_archive'')', @n_arch, 'nothing was dropped');
CALL tap.log_count_is('t.events', 'export', 'ok', 2, 'part_log: two ok rows for events');
CALL tap.log_count_is('t.logs', 'export', 'ok', 2, 'part_log: two ok rows for logs');
CALL tap.log_count_is('t.plain', 'export', 'ok', 0, 'part_log: no export row for plain');

-- ---- a second call finds nothing to do ---------------------------------------------------------------
SET @h = (SELECT SHA2(GROUP_CONCAT(CONCAT_WS('|', id, status, started_at, finished_at) ORDER BY id), 256) FROM partman.part_export);
CALL tap.lives_ok('CALL partman.export_pending(NULL)', 'second export_pending(NULL)');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'second call: empty result');
CALL tap.query_is('SELECT SHA2(GROUP_CONCAT(CONCAT_WS(''|'', id, status, started_at, finished_at) ORDER BY id), 256) = @h FROM partman.part_export', '1',
                  'second call: manifest unchanged');
CALL tap.log_count_is(NULL, 'export', 'ok', 4, 'second call: no new export row in part_log');

-- ---- one table: p_table; a partition with a verified row in another format is skipped -----------------
CALL t.mk_archive('events', 'p20261112');
CALL t.mk_archive('logs', 'p20261112');
CALL t.mk_archive('events', 'p20261113');
CALL partman.record_export('t.events', 'p20261113', '{"format": "parquet", "rows": 2, "target": "s3://cold/events/p20261113.parquet"}');
CALL tap.query_is('SELECT status FROM partman.part_export WHERE partition_name = ''p20261113'' AND format = ''parquet''', 'verified', 'record_export: the parquet row is verified');
CALL tap.lives_ok('CALL partman.export_pending(''t.events'')', 'export_pending(''t.events'')');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '1', 'one export: the new archive only');
CALL tap.query_is('SELECT statement LIKE ''%`t`.`events_p20261112` INTO OUTFILE%'' FROM partman.partman_result', '1', 'it is the archive of p20261112');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export WHERE parent_table = ''events'' AND partition_name = ''p20261112'' AND format = ''csv'' AND status = ''verified''',
                  '1', 'manifest: events p20261112 verified');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export WHERE partition_name = ''p20261113''', '1',
                  'p20261113 has a verified parquet row: not exported again as csv');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export WHERE parent_table = ''logs'' AND partition_name = ''p20261112''', '0',
                  'export_pending(''t.events'') leaves logs alone');
CALL tap.lives_ok('CALL partman.export_pending(''t.logs'')', 'export_pending(''t.logs'')');
CALL tap.query_is('SELECT GROUP_CONCAT(CONCAT(format, '':'', status)) FROM partman.part_export WHERE parent_table = ''logs'' AND partition_name = ''p20261112''',
                  'text:verified', 'manifest: logs p20261112 exported as text');

-- ---- the format setting of the table --------------------------------------------------------------------
CALL t.mk_archive('events', 'p20261114');
UPDATE partman.part_config SET export_format = 'text' WHERE table_name = 'events';
CALL tap.lives_ok('CALL partman.export_pending(''t.events'')', 'export_pending with export_format text');
CALL tap.query_is('SELECT CONCAT(format, '':'', status) FROM partman.part_export WHERE parent_table = ''events'' AND partition_name = ''p20261114''',
                  'text:verified', 'manifest: events p20261114 exported as text');
CALL tap.query_is('SELECT LOAD_FILE(CONCAT(@dir, @pe, ''_p20261114.txt'')) = CONCAT(''8'', CHAR(9), ''2026-11-14 08:00:00'', CHAR(9), ''h'', CHAR(10))', '1',
                  'the .txt file is written');
UPDATE partman.part_config SET export_format = 'csv' WHERE table_name = 'events';

-- ---- a failing table does not stop the next one; a failed row is replaced on the next call -------------
CALL t.mk_archive('events', 'p20261115');
CALL t.mk_archive('logs', 'p20261114');
SET @good = (SELECT export_target FROM partman.part_config WHERE table_name = 'events');
UPDATE partman.part_config SET export_target = 'file:///mpm_no_such_dir/prefix' WHERE table_name = 'events';
CALL tap.lives_ok('CALL partman.export_pending(NULL)', 'export_pending(NULL) with a table that cannot export');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '2', 'result: one row per export');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE message REGEXP ''^p20261115 not exported: errno [0-9]+: ''', '1', 'result: events p20261115 failed');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result WHERE message = ''verified''', '1', 'result: logs p20261114 verified after it');
CALL tap.query_is('SELECT status FROM partman.part_export WHERE parent_table = ''events'' AND partition_name = ''p20261115''', 'failed', 'manifest: events p20261115 failed');
CALL tap.query_is('SELECT status FROM partman.part_export WHERE parent_table = ''logs'' AND partition_name = ''p20261114''', 'verified', 'manifest: logs p20261114 verified');
CALL tap.query_is('SELECT COUNT(*) FROM t.events_p20261115', '1', 'the archive of the failed export is intact');
UPDATE partman.part_config SET export_target = @good WHERE table_name = 'events';
CALL tap.lives_ok('CALL partman.export_pending(''t.events'')', 'retry after the target is fixed');
CALL tap.query_is('SELECT CONCAT(status, '':'', COALESCE(error, ''no error''), '':'', rows_exported) FROM partman.part_export WHERE parent_table = ''events'' AND partition_name = ''p20261115''',
                  'verified:no error:1', 'the failed row was replaced by a verified one');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export WHERE parent_table = ''events'' AND partition_name = ''p20261115''', '1', 'still one row for it');
CALL tap.query_is('SELECT LOAD_FILE(CONCAT(@dir, @pe, ''_p20261115.csv'')) = CONCAT(''9,"2026-11-15 08:00:00","i"'', CHAR(10))', '1', 'and the file is there');

-- ---- refusals --------------------------------------------------------------------------------------------
CALL tap.throws_ok('CALL partman.export_pending(''t.plain'')', '^partman: export_target is not set for t.plain$', 'a table without export_target is refused');
CALL tap.throws_ok('CALL partman.export_pending(''t.nope'')', '^partman: not managed: t.nope$', 'an unmanaged table is refused');
UPDATE partman.part_config SET export_target = '' WHERE table_name = 'plain';
CALL tap.throws_ok('CALL partman.export_pending(''t.plain'')', '^partman: export_target is not set for t.plain$', 'an empty export_target counts as not set');
CALL tap.lives_ok('CALL partman.export_pending(NULL)', 'NULL with an empty export_target on plain');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'plain is not exported by NULL either');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export WHERE parent_table = ''plain''', '0', 'no manifest row for plain');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA IN (''t'', ''t_archive'')', CONCAT(@n_arch + 6),
                  'no archive table was dropped by any call');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''export_drop''', '0', 'no export_drop row in part_log');

CALL tap.finish();
