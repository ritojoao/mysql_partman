-- cold tier: export_pending. An export of the live partition does not stand for the archive table that retention makes
-- later; and verified archive tables cost no read of the columns of the whole schema.
CALL tap.plan(10);
CALL tap.set_now('2026-11-10 12:00:00');
SET @partman_quiet = 1;
TRUNCATE partman.part_export;

SET @dir = COALESCE(NULLIF(@@secure_file_priv, ''), '/tmp/');
SET @dir = IF(RIGHT(@dir, 1) = '/', @dir, CONCAT(@dir, '/'));
SET @pfx = CONCAT('mpmfix_live', SUBSTRING(REPLACE(UUID(), '-', ''), 1, 10));
SET @tgt = CONCAT('file://', @dir, @pfx);

CREATE TABLE t.lv (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at));
CALL partman.create_parent('t.lv', 'created_at', 'time', '1 day', 3);
INSERT INTO t.lv VALUES (1, '2026-11-10 08:00:00'), (2, '2026-11-10 09:00:00');
UPDATE partman.part_config SET export_target = @tgt WHERE table_name = 'lv';
CALL partman.export_partition('t.lv', 'p20261110', NULL);
INSERT INTO t.lv VALUES (3, '2026-11-10 10:00:00');
CREATE TABLE t.lv_p20261110 LIKE t.lv;
ALTER TABLE t.lv_p20261110 REMOVE PARTITIONING;
ALTER TABLE t.lv EXCHANGE PARTITION p20261110 WITH TABLE t.lv_p20261110;

CALL tap.lives_ok('CALL partman.export_pending(''t.lv'')', 'export_pending after the exchange');
CALL tap.query_is('SELECT CONCAT(status, '':'', rows_exported, '':'', archive_table) FROM partman.part_export', 'verified:3:lv_p20261110',
                  'the archive table is exported and the manifest row names it');
CALL tap.query_is('SELECT target_uri = CONCAT(@dir, @pfx, ''_p20261110.archive.csv'') FROM partman.part_export', '1', 'under a new file name');
CALL tap.query_is('SELECT LENGTH(LOAD_FILE(target_uri)) - LENGTH(REPLACE(LOAD_FILE(target_uri), CHAR(10), '''')) FROM partman.part_export', '3', 'with the three rows');
CALL tap.lives_ok('CALL partman.restore_partition(''t.lv'', ''p20261110'', JSON_OBJECT(''dry_run'', true, ''allow_live'', true, ''replace'', true, ''target'', @tgt))', 'dry run with the target option');
CALL tap.query_is('SELECT statement LIKE ''%\\_p20261110.archive.csv%'' FROM partman.partman_result', '1', 'it reads the archive file');

-- 40 verified archive tables: the columns of the schema are not read once per table
DELIMITER $$
CREATE PROCEDURE t.mk_many()
BEGIN
  DECLARE i INT DEFAULT 0;
  WHILE i < 40 DO
    SET i = i + 1;
    SET @q = CONCAT('CREATE TABLE t.lv_x', i, ' (id BIGINT NOT NULL, created_at DATETIME NOT NULL, PRIMARY KEY (id, created_at))');
    PREPARE s FROM @q; EXECUTE s; DEALLOCATE PREPARE s;
    INSERT INTO partman.part_export (parent_schema, parent_table, partition_name, archive_schema, archive_table, format,
                                     rows_table, rows_exported, status)
    VALUES ('t', 'lv', CONCAT('x', i), 't', CONCAT('lv_x', i), 'csv', 0, 0, 'verified');
  END WHILE;
END$$
DELIMITER ;
CALL t.mk_many();
CALL partman.export_pending('t.lv');
FLUSH STATUS;
CALL partman.export_pending('t.lv');
SET @reads = (SELECT SUM(VARIABLE_VALUE) FROM performance_schema.session_status WHERE VARIABLE_NAME LIKE 'Handler\_read%');
CALL tap.query_is('SELECT COUNT(*) FROM partman.partman_result', '0', 'nothing left to export');
CALL tap.query_is('SELECT COUNT(*) FROM partman.part_export', '41', 'manifest unchanged');
CALL tap.query_is('SELECT IF(@reads < 1500, ''few'', @reads)', 'few', 'handler reads do not grow with tables times columns');
CALL tap.query_is('SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = ''t'' AND TABLE_NAME LIKE ''lv\_%''', '41', 'nothing dropped');

CALL tap.finish();
