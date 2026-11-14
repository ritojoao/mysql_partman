-- cold tier in run_maintenance: retention with retention_keep_table = 1 makes the archive table (warm), the cold step
-- exports it (part_export, part_log) and drops it only after export_warm_retention, only when the manifest row is
-- verified with equal counts and the archive still has that many rows. A failing export of one table does not stop the
-- others. Clock: tap.set_now.
CALL tap.plan(54);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
TRUNCATE partman.part_export;
SET SESSION group_concat_max_len = 1000000;

SET @dir = COALESCE(NULLIF(@@secure_file_priv, ''), '/tmp/');
SET @dir = IF(RIGHT(@dir, 1) = '/', @dir, CONCAT(@dir, '/'));
SET @u = SUBSTRING(REPLACE(UUID(), '-', ''), 1, 10);
SET @pe = CONCAT('mpmcold_e', @u);
SET @pl = CONCAT('mpmcold_l', @u);
SET @po = CONCAT('mpmcold_o', @u);
SET @bad = 'file:///mpm_no_such_dir/prefix';

CREATE TABLE t.events (id BIGINT NOT NULL, created_at DATETIME NOT NULL, note VARCHAR(20), PRIMARY KEY (id, created_at));
CREATE TABLE t.logs   (id BIGINT NOT NULL, created_at DATETIME NOT NULL, note VARCHAR(20), PRIMARY KEY (id, created_at));
CREATE TABLE t.other  (id BIGINT NOT NULL, created_at DATETIME NOT NULL, note VARCHAR(20), PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.events', 'created_at', 'time', '1 day', 3);
CALL partman.create_parent('t.logs', 'created_at', 'time', '1 day', 3);
CALL partman.create_parent('t.other', 'created_at', 'time', '1 day', 3);
INSERT INTO t.events VALUES (1, '2026-11-10 08:00:00', 'a'), (2, '2026-11-10 09:00:00', NULL), (3, '2026-11-11 08:00:00', 'c');
INSERT INTO t.logs   VALUES (1, '2026-11-10 08:00:00', 'l1'), (2, '2026-11-11 08:00:00', 'l2');
INSERT INTO t.other  VALUES (1, '2026-11-10 08:00:00', 'o1'), (2, '2026-11-11 08:00:00', 'o2');
UPDATE partman.part_config SET retention = '1 day', retention_keep_table = 1, export_warm_retention = '1 day';
UPDATE partman.part_config SET export_target = CONCAT('file://', @dir, @pe) WHERE table_name = 'events';
UPDATE partman.part_config SET export_target = @bad WHERE table_name = 'logs';
UPDATE partman.part_config SET export_target = CONCAT('file://', @dir, @po) WHERE table_name = 'other';

CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE export_format = ''csv'' AND export_warm_retention = ''1 day''', '3',
                  'part_config: export_format defaults to csv, export_warm_retention set');

-- ---- run 1 (2026-11-12 12:00): p20261110 expires; archive, export; the archive stays inside the warm window ----
CALL tap.set_now('2026-11-12 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run 1');
CALL tap.hasnt_partition('t', 'events', 'p20261110', 'events: retention took the partition');
CALL tap.query_is('SELECT COUNT(*) FROM t.events_p20261110', '2', 'events: archive table holds the rows');
CALL tap.query_is('SELECT CONCAT_WS(''|'', status, rows_table, rows_exported, archive_table) FROM partman.part_export WHERE parent_table = ''events''',
                  'verified|2|2|events_p20261110', 'events: exported and verified');
SET @file = CONCAT(@dir, @pe, '_p20261110.csv');
SET @want = CONCAT('1,"2026-11-10 08:00:00","a"', CHAR(10), '2,"2026-11-10 09:00:00",\\N', CHAR(10));
CALL tap.query_is('SELECT LOAD_FILE(@file) = @want', '1', 'events: the file holds the archive rows');
CALL tap.query_is('SELECT CONCAT_WS(''|'', status, rows_table, rows_exported) FROM partman.part_export WHERE parent_table = ''other''',
                  'verified|1|1', 'other: exported after the failing table, verified');
CALL tap.query_is('SELECT CONCAT(status, ''|'', rows_table, ''|'', COALESCE(rows_exported, ''NULL'')) FROM partman.part_export WHERE parent_table = ''logs''',
                  'failed|1|NULL', 'logs: the export failed, the manifest says so');
CALL tap.query_is('SELECT error REGEXP ''^errno [0-9]+: '' FROM partman.part_export WHERE parent_table = ''logs''', '1', 'logs: with the error');
CALL tap.query_is('SELECT COUNT(*) FROM t.logs_p20261110', '1', 'logs: the archive table is intact');
CALL tap.log_count_is('t.logs', 'export', 'error', 1, 'part_log: the failed export is logged for logs');
CALL tap.log_count_is('t.events', 'export', 'ok', 1, 'part_log: the export is logged for events');
CALL tap.log_count_is('t.other', 'export', 'ok', 1, 'part_log: the export is logged for other');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''maintenance'' AND status = ''error''', '0', 'a failed export is not a maintenance error');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_config WHERE maintenance_last_run IS NULL', '0', 'maintenance_last_run is set for every table');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''export_drop''', '0', 'nothing dropped yet: the archives are inside the window');
CALL tap.has_partition('t', 'other', 'p20261111', 'other: the partition that did not expire is still there');

-- ---- run 2 (2026-11-13 11:00): still inside the window of 1 day after the export ----------------------------
-- an extra row lands in the archive of other: its count no longer equals the manifest
INSERT INTO t.other_p20261110 VALUES (77, '2026-11-10 10:00:00', 'extra');
CALL tap.set_now('2026-11-13 11:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run 2');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events_p20261110''', '1', 'events: archive of p20261110 still there (window)');
CALL tap.query_is('SELECT GROUP_CONCAT(partition_name ORDER BY partition_name) FROM partman.part_export WHERE parent_table = ''events''',
                  'p20261110,p20261111', 'events: p20261111 was archived and exported by this run');
CALL tap.query_is('SELECT status FROM partman.part_export WHERE parent_table = ''logs'' AND partition_name = ''p20261110''', 'failed', 'logs: still failed (retried, same target)');
CALL tap.log_count_is('t.logs', 'export', 'error', 3, 'part_log: logs failed again (p20261110 retried, p20261111 new)');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''export_drop''', '0', 'still nothing dropped');

-- ---- run 3 (2026-11-13 12:01): the first export is older than 1 day ----------------------------------------
CALL tap.set_now('2026-11-13 12:01:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run 3');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events_p20261110''', '0',
                  'events: verified and older than the window: archive dropped');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''events_p20261111''', '1',
                  'events: the newer archive is kept');
CALL tap.query_is('SELECT status FROM partman.part_export WHERE parent_table = ''events'' AND partition_name = ''p20261110''', 'verified',
                  'events: the manifest row of the dropped archive stays verified');
CALL tap.query_is('SELECT LOAD_FILE(CONCAT(@dir, @pe, ''_p20261110.csv'')) IS NOT NULL', '1', 'events: the exported file is still there');
CALL tap.log_count_is('t.events', 'export_drop', 'ok', 1, 'part_log: one export_drop ok row for events');
CALL tap.query_is('SELECT statement FROM partman.part_log WHERE action = ''export_drop'' AND status = ''ok''',
                  'DROP TABLE `t`.`events_p20261110`', 'part_log: the DROP TABLE statement');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''other_p20261110''', '1',
                  'other: the archive with an extra row is not dropped');
CALL tap.log_count_is('t.other', 'export_drop', 'alert', 1, 'part_log: an alert for the extra row');
CALL tap.query_is('SELECT message FROM partman.part_log WHERE action = ''export_drop'' AND status = ''alert''',
                  'archive table other_p20261110 not dropped: it has 2 rows, the manifest 1', 'part_log: the alert names the counts');
CALL tap.query_is('SELECT COUNT(*) FROM t.other_p20261110', '2', 'other: the extra row is still there');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''logs_p20261110''', '1',
                  'logs: the archive of the failed export is not dropped');
CALL tap.query_is('SELECT status FROM partman.part_export WHERE parent_table = ''logs'' AND partition_name = ''p20261110''', 'failed', 'logs: still failed');

-- ---- run 4: the logs target is fixed: the failed rows are replaced, the new archives stay inside the window --
UPDATE partman.part_config SET export_target = CONCAT('file://', @dir, @pl) WHERE table_name = 'logs';
CALL tap.set_now('2026-11-13 12:02:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run 4');
CALL tap.query_is('SELECT GROUP_CONCAT(CONCAT(partition_name, '':'', status) ORDER BY partition_name) FROM partman.part_export WHERE parent_table = ''logs''',
                  'p20261110:verified,p20261111:verified', 'logs: both archives exported and verified');
CALL tap.query_is('SELECT LOAD_FILE(CONCAT(@dir, @pl, ''_p20261111.csv'')) = CONCAT(''2,"2026-11-11 08:00:00","l2"'', CHAR(10))', '1', 'logs: the file is written');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME IN (''logs_p20261110'', ''logs_p20261111'')', '2',
                  'logs: verified just now, so not dropped');

-- ---- run 5 (2026-11-15 12:00): the window passed for everything exported before ------------------------------
CALL tap.set_now('2026-11-15 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run 5');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME IN (''logs_p20261110'', ''logs_p20261111'', ''events_p20261111'')', '0',
                  'logs and events archives, verified and old: dropped');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''other_p20261110''', '1', 'other: still blocked by the extra row');
CALL tap.log_count_is('t.other', 'export_drop', 'alert', 3, 'part_log: the alert is repeated by every run (runs 3, 4 and 5)');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''other_p20261111''', '0',
                  'other: p20261111, verified before the window, is dropped');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export WHERE status <> ''verified''', '0', 'every manifest row is verified');
-- the archives made by this run were exported just now: inside the window, still there
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME REGEXP ''^(events|logs|other)_p2026111[2-9]$''', '6',
                  'archives made and exported in run 5 (p20261112 and p20261113 of three tables) are inside the window');

-- the extra row goes: the next run drops it
DELETE FROM t.other_p20261110 WHERE id = 77;
CALL tap.set_now('2026-11-15 12:01:00');
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run 6');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''other_p20261110''', '0',
                  'other: counts equal again: archive dropped');
CALL tap.log_count_is('t.other', 'export_drop', 'alert', 3, 'no new alert');

-- ---- run_maintenance with dry_run: no export, no drop, no manifest change --------------------------------------
SET @h = (SELECT SHA2(GROUP_CONCAT(CONCAT_WS('|', id, status, started_at, finished_at) ORDER BY id), 256) FROM partman.part_export);
SET @n_tab = (SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = 't');
SET @n_files = (SELECT COUNT(*) FROM partman.part_export);
CALL tap.set_now('2026-11-20 12:00:00');
CALL tap.lives_ok('CALL partman.run_maintenance_table(''t.events'', 0, 1)', 'a dry run of the maintenance in the far future');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''export_drop'' AND status = ''dry_run''', '2', 'dry run: the two archives past the window would be dropped (export_drop dry_run rows)');
CALL tap.query_is('SELECT SHA2(GROUP_CONCAT(CONCAT_WS(''|'', id, status, started_at, finished_at) ORDER BY id), 256) = @h FROM partman.part_export', '1',
                  'dry run: the manifest is unchanged');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t''', @n_tab, 'dry run: no table dropped');
CALL tap.finish();
