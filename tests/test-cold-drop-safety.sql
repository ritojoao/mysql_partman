-- cold tier: an archive table is never dropped without a verified manifest row with equal counts, older than
-- export_warm_retention, for an archive table that still has that many rows; export_partition never drops.
-- Every export of t.safe fails (a directory that does not exist), so the manifest rows crafted below are what decides.
-- Manifest cases for the archives t.safe_p1 .. p11:
--   p1 failed, p2 exported, p3 verified with rows_table <> rows_exported, p4 verified but recent, p5 no manifest row,
--   p6 verified and old (the only one dropped), p7 verified and old but the archive has an extra row, p8 verified but the
--   archive table is gone, p9 verified with finished_at NULL, p10 verified for a live partition (archive_table NULL),
--   p11 verified and old whose "archive" is the managed table itself.
CALL tap.plan(43);
CALL tap.set_now('2026-11-12 12:00:00');
SET @partman_quiet = 1;
TRUNCATE partman.part_export;
SET SESSION group_concat_max_len = 1000000;

SET @dir = COALESCE(NULLIF(@@secure_file_priv, ''), '/tmp/');
SET @dir = IF(RIGHT(@dir, 1) = '/', @dir, CONCAT(@dir, '/'));
SET @u = SUBSTRING(REPLACE(UUID(), '-', ''), 1, 10);
SET @good = CONCAT('file://', @dir, 'mpmcold_s', @u);

CREATE TABLE t.safe (id BIGINT NOT NULL, created_at DATETIME NOT NULL, note VARCHAR(20), PRIMARY KEY (id, created_at));
CALL tap.lives_ok('CALL partman.create_parent(''t.safe'', ''created_at'', ''time'', ''1 day'', 3)', 'create_parent');
INSERT INTO t.safe VALUES (1, '2026-11-12 08:00:00', 'live1'), (2, '2026-11-12 09:00:00', 'live2');
UPDATE partman.part_config SET export_target = 'file:///mpm_no_such_dir/prefix', export_warm_retention = NULL WHERE table_name = 'safe';
SET @id = (SELECT id FROM partman.part_config WHERE table_name = 'safe');

DELIMITER $$
CREATE PROCEDURE t.mk(IN p_part VARCHAR(64), IN p_rows INT)
BEGIN
  SET @q = CONCAT('CREATE TABLE t.safe_', p_part, ' LIKE t.safe');
  PREPARE s FROM @q; EXECUTE s; DEALLOCATE PREPARE s;
  SET @q = CONCAT('ALTER TABLE t.safe_', p_part, ' REMOVE PARTITIONING');
  PREPARE s FROM @q; EXECUTE s; DEALLOCATE PREPARE s;
  SET @q = CONCAT('INSERT INTO t.safe_', p_part, ' VALUES (1, ''2026-11-10 08:00:00'', ''x'')');
  PREPARE s FROM @q; EXECUTE s; DEALLOCATE PREPARE s;
  IF p_rows > 1 THEN
    SET @q = CONCAT('INSERT INTO t.safe_', p_part, ' VALUES (2, ''2026-11-10 09:00:00'', ''extra'')');
    PREPARE s FROM @q; EXECUTE s; DEALLOCATE PREPARE s;
  END IF;
END$$
CREATE PROCEDURE t.man(IN p_part VARCHAR(64), IN p_archive VARCHAR(64), IN p_status VARCHAR(16),
                       IN p_rt BIGINT, IN p_re BIGINT, IN p_started DATETIME, IN p_finished DATETIME)
BEGIN
  INSERT INTO partman.part_export (parent_schema, parent_table, partition_name, archive_schema, archive_table, target_uri,
                                   format, rows_table, rows_exported, status, error, started_at, finished_at)
  VALUES ('t', 'safe', p_part, IF(p_archive IS NULL, NULL, 't'), p_archive, 'file:///old/prefix', 'csv', p_rt, p_re, p_status,
          NULL, p_started, p_finished);
END$$
DELIMITER ;

CALL t.mk('p1', 1); CALL t.mk('p2', 1); CALL t.mk('p3', 1); CALL t.mk('p4', 1); CALL t.mk('p5', 1);
CALL t.mk('p6', 1); CALL t.mk('p7', 2); CALL t.mk('p9', 1); CALL t.mk('p10', 1);
CALL t.man('p1', 'safe_p1', 'failed', 1, NULL, '2026-11-01 00:00:00', '2026-11-01 00:00:00');
CALL t.man('p2', 'safe_p2', 'exported', NULL, NULL, '2026-11-01 00:00:00', NULL);
CALL t.man('p3', 'safe_p3', 'verified', 1, 2, '2026-11-01 00:00:00', '2026-11-01 00:00:00');
CALL t.man('p4', 'safe_p4', 'verified', 1, 1, '2026-11-12 11:00:00', '2026-11-12 11:00:00');
CALL t.man('p6', 'safe_p6', 'verified', 1, 1, '2026-11-01 00:00:00', '2026-11-01 00:00:00');
CALL t.man('p7', 'safe_p7', 'verified', 1, 1, '2026-11-01 00:00:00', '2026-11-01 00:00:00');
CALL t.man('p8', 'safe_p8', 'verified', 1, 1, '2026-11-01 00:00:00', '2026-11-01 00:00:00');
CALL t.man('p9', 'safe_p9', 'verified', 1, 1, '2026-11-01 00:00:00', NULL);
CALL t.man('p10', NULL, 'verified', 1, 1, '2026-11-01 00:00:00', '2026-11-01 00:00:00');
CALL t.man('p11', 'safe', 'verified', 1, 1, '2026-11-01 00:00:00', '2026-11-01 00:00:00');
SET @all = 'safe_p1,safe_p10,safe_p2,safe_p3,safe_p4,safe_p5,safe_p6,safe_p7,safe_p9';
SET @tabs = 'SELECT GROUP_CONCAT(TABLE_NAME ORDER BY TABLE_NAME) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME REGEXP ''^safe_p''';
CALL tap.query_is(@tabs, @all, 'setup: nine archive tables');

-- ---- export_warm_retention NULL: never ------------------------------------------------------------------
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run with export_warm_retention NULL');
CALL tap.query_is(@tabs, @all, 'NULL: no archive table dropped, even the verified old one');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''export_drop''', '0', 'NULL: nothing logged for export_drop');
CALL tap.query_is('SELECT GROUP_CONCAT(CONCAT(partition_name, '':'', status) ORDER BY id) FROM partman.part_export',
                  'p1:failed,p2:failed,p3:verified,p4:verified,p6:verified,p7:verified,p8:verified,p9:verified,p10:failed,p11:verified,p5:failed',
                  'the export attempts failed (failed rows replace failed and exported ones, p5 gets a row, and p10, verified for the live partition only, is tried too); other verified rows untouched');
CALL tap.query_is('SELECT COUNT(*) FROM t.safe', '2', 'the managed table is intact');

-- ---- invalid export_warm_retention: an alert, nothing dropped -------------------------------------------
UPDATE partman.part_config SET export_warm_retention = '0 day' WHERE id = @id;
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run with export_warm_retention 0 day');
UPDATE partman.part_config SET export_warm_retention = 'soon' WHERE id = @id;
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run with export_warm_retention soon');
UPDATE partman.part_config SET export_warm_retention = '1 fortnight' WHERE id = @id;
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run with export_warm_retention 1 fortnight');
CALL tap.log_count_is('t.safe', 'export_drop', 'alert', 3, 'three alerts for the three invalid values');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''export_drop'' AND status = ''alert'' AND message = ''export_warm_retention must be ''''<n> <unit>'''' with n >= 1, got ''''soon'''': no archive table dropped''',
                  '1', 'the alert quotes the value');
CALL tap.query_is(@tabs, @all, 'invalid values: nothing dropped');

-- ---- a valid value: only p6 goes -------------------------------------------------------------------------
UPDATE partman.part_config SET export_warm_retention = '1 day' WHERE id = @id;
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run with export_warm_retention 1 day');
CALL tap.query_is(@tabs, 'safe_p1,safe_p10,safe_p2,safe_p3,safe_p4,safe_p5,safe_p7,safe_p9', 'only the verified, old, equal-count archive p6 is dropped');
CALL tap.log_count_is('t.safe', 'export_drop', 'ok', 1, 'one export_drop ok row');
CALL tap.query_is('SELECT statement FROM partman.part_log WHERE action = ''export_drop'' AND status = ''ok''', 'DROP TABLE `t`.`safe_p6`', 'it is the DROP of p6');
CALL tap.query_is('SELECT message FROM partman.part_log WHERE action = ''export_drop'' AND status = ''alert'' AND message LIKE ''archive table%''',
                  'archive table safe_p7 not dropped: it has 2 rows, the manifest 1', 'p7: an alert, the extra row keeps the archive');
CALL tap.query_is('SELECT COUNT(*) FROM t.safe_p7', '2', 'p7: both rows still there');
CALL tap.query_is('SELECT COUNT(*) FROM t.safe', '2', 'p11: the managed table was not dropped');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''safe'' AND TABLE_TYPE = ''BASE TABLE''', '1', 'p11: still a table');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.PARTITIONS WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME = ''safe'' AND PARTITION_NAME IS NOT NULL', '5',
                  'p11: and still partitioned (4 + pmax)');
CALL tap.query_is('SELECT status FROM partman.part_export WHERE partition_name = ''p6''', 'verified', 'p6: the manifest row stays');

-- ---- export_partition never drops ------------------------------------------------------------------------
SET @sql = CONCAT('CALL partman.export_partition(''t.safe'', ''p5'', JSON_OBJECT(''overwrite'', TRUE, ''target'', ''', @good, '''))');
CALL tap.lives_ok(@sql, 'export_partition of p5 (failed row, good target, overwrite)');
CALL tap.query_is('SELECT status FROM partman.part_export WHERE partition_name = ''p5''', 'verified', 'p5: verified now');
UPDATE partman.part_export SET started_at = '2026-11-01 00:00:00', finished_at = '2026-11-01 00:00:00' WHERE partition_name = 'p5';
SET @sql = CONCAT('CALL partman.export_partition(''t.safe'', ''p7'', JSON_OBJECT(''overwrite'', TRUE, ''target'', ''', @good, '''))');
CALL tap.lives_ok(@sql, 'export_partition of p7 (the archive with the extra row)');
CALL tap.query_is('SELECT CONCAT(status, '':'', rows_table, ''/'', rows_exported) FROM partman.part_export WHERE partition_name = ''p7''', 'verified:2/2',
                  'p7: the manifest now says 2/2');
UPDATE partman.part_export SET started_at = '2026-11-01 00:00:00', finished_at = '2026-11-01 00:00:00' WHERE partition_name = 'p7';
CALL tap.query_is(@tabs, 'safe_p1,safe_p10,safe_p2,safe_p3,safe_p4,safe_p5,safe_p7,safe_p9', 'export_partition dropped nothing, though p5 and p7 are verified and old');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''export_drop'' AND status = ''ok''', '1', 'and logged no export_drop');
-- a run drops them now, and only them
CALL tap.lives_ok('CALL partman.run_maintenance()', 'run after export_partition');
CALL tap.query_is(@tabs, 'safe_p1,safe_p10,safe_p2,safe_p3,safe_p4,safe_p9', 'the maintenance run drops p5 and p7 (verified, old, counts equal)');
CALL tap.log_count_is('t.safe', 'export_drop', 'ok', 3, 'three export_drop ok rows in all');

-- ---- failed and exported with equal counts and old dates: the drop step itself still refuses --------------
UPDATE partman.part_export SET status = 'exported', rows_table = 1, rows_exported = 1, finished_at = '2026-11-01 00:00:00' WHERE partition_name = 'p2';
UPDATE partman.part_export SET status = 'failed', rows_table = 1, rows_exported = 1, finished_at = '2026-11-01 00:00:00' WHERE partition_name = 'p1';
CALL tap.lives_ok('CALL partman._export_warm_drop(@id, 0, @failed)', '_export_warm_drop called directly');
CALL tap.query_is(@tabs, 'safe_p1,safe_p10,safe_p2,safe_p3,safe_p4,safe_p9', 'status exported or failed: not dropped, whatever the counts and the date');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''export_drop'' AND status = ''ok''', '3', 'no new export_drop ok row');
UPDATE partman.part_export SET status = 'verified' WHERE partition_name IN ('p1', 'p2');
CALL tap.lives_ok('CALL partman._export_warm_drop(@id, 0, @failed)', 'the same call with the two rows verified');
CALL tap.query_is(@tabs, 'safe_p10,safe_p3,safe_p4,safe_p9', 'now p1 and p2 go, and p3 (counts differ), p4 (recent), p9 (no finished_at) and p10 (no archive table) stay');
CALL tap.query_is('SELECT COUNT(*) FROM t.safe', '2', 'the managed table is still intact');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME IN (''safe_p3'', ''safe_p4'', ''safe_p9'', ''safe_p10'')', '4',
                  'the four archives that must stay are there');

-- ---- a dry run of the drop step: statements only ----------------------------------------------------------------
UPDATE partman.part_export SET finished_at = '2026-11-01 00:00:00', rows_exported = 1 WHERE partition_name IN ('p3', 'p9');
CALL tap.lives_ok('CALL partman._export_warm_drop(@id, 1, @failed)', 'dry run of the drop step');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME IN (''safe_p3'', ''safe_p9'')', '2', 'dry run: nothing dropped');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''export_drop'' AND status = ''dry_run'' AND statement IN (''DROP TABLE `t`.`safe_p3`'', ''DROP TABLE `t`.`safe_p9`'')',
                  '2', 'dry run: a dry_run row per table that would go');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_log WHERE action = ''export_drop'' AND status = ''ok''', '5', 'only the real drops are ok rows');
CALL tap.finish();
