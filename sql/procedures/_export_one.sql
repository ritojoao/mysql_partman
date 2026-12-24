DROP PROCEDURE IF EXISTS _export_one;

DELIMITER $$

-- Export one partition to the cold tier and write the manifest (part_export) and part_log (action 'export'). Behind
-- export_partition and the maintenance step. The caller holds partman.maintenance when it needs it. Never drops anything.
--   p_target   s3-<region>://bucket/prefix (SELECT ... INTO OUTFILE S3) or file:///dir/prefix (INTO OUTFILE), already checked
--   p_format   csv or text
--   p_dry_run  log and return the statement, write nothing and leave the manifest alone
--   p_overwrite  1 = replace an existing manifest row (S3: OVERWRITE ON); 0 = an existing row is an error
--   p_status   dry_run, verified or failed (a failed export is not an error of this call: it is in part_export and part_log)
-- An archive table that restore_partition created ('[partman:restored]' in its comment) is refused: it may still be
-- waiting for its load, and its export would replace the manifest of the good file.
-- A source with INVISIBLE columns is refused: SELECT * leaves them out, so the file would lose their values.
-- A file:/// export of an archive table that follows an export of the live partition is written to
-- <prefix>_<partition>.archive.<ext>: the server never overwrites the older file.
-- The rows of the source are counted first; the export counts as verified only when ROW_COUNT() of the
-- SELECT ... INTO OUTFILE equals the count.
CREATE PROCEDURE _export_one(IN p_id INT UNSIGNED, IN p_partition VARCHAR(64), IN p_target VARCHAR(512),
                             IN p_format VARCHAR(8), IN p_dry_run BOOL, IN p_overwrite BOOL,
                             OUT p_status VARCHAR(16), OUT p_msg TEXT)
BEGIN
  DECLARE v_schema, v_table, v_aschema, v_archive, v_safe VARCHAR(64);
  DECLARE v_src, v_stmt TEXT;
  DECLARE v_uri VARCHAR(1024);
  DECLARE v_sschema, v_stable VARCHAR(64);
  DECLARE v_ext VARCHAR(16);
  DECLARE v_isarch BOOL;
  DECLARE v_lwt INT UNSIGNED;
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE v_errno INT DEFAULT 0;
  DECLARE v_emsg TEXT;
  DECLARE v_count, v_rows BIGINT;
  DECLARE v_prev VARCHAR(16);
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    SET SESSION lock_wait_timeout = v_old_lwt;
    RESIGNAL;
  END;

  SELECT table_schema, table_name, lock_wait_timeout INTO v_schema, v_table, v_lwt FROM part_config WHERE id = p_id;
  CALL _export_source(p_id, p_partition, v_aschema, v_archive, v_src, v_isarch);
  SET v_sschema = IF(v_isarch, v_aschema, v_schema), v_stable = IF(v_isarch, v_archive, v_table);
  IF v_isarch AND EXISTS (SELECT 1 FROM information_schema.TABLES
                           WHERE TABLE_SCHEMA = v_aschema AND TABLE_NAME = v_archive
                             AND TABLE_COMMENT LIKE '%[partman:restored]%') THEN
    CALL _fail('cannot export a restored table: remove [partman:restored] from its comment first');
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.COLUMNS
              WHERE TABLE_SCHEMA = v_sschema AND TABLE_NAME = v_stable
                AND EXTRA LIKE '%INVISIBLE%' AND EXTRA NOT REGEXP 'VIRTUAL|STORED') THEN
    CALL _fail('cannot export a table with INVISIBLE columns, SELECT * leaves them out: make them VISIBLE');
  END IF;
  -- a partition name goes into a file or object name: no path separators
  SET v_safe = REPLACE(REPLACE(p_partition, '/', '_'), '\\', '_');
  IF LEFT(p_target, 3) = 's3-' THEN
    SET v_uri = CONCAT(p_target, '_', v_safe);
    SET v_stmt = CONCAT('SELECT * FROM ', v_src, ' INTO OUTFILE S3 ', QUOTE(v_uri),
                        IF(p_format = 'csv', ' FORMAT CSV HEADER', ' FORMAT TEXT'),
                        IF(p_overwrite, ' OVERWRITE ON', ''));
  ELSE
    SET v_ext = IF(p_format = 'csv', '.csv', '.txt');
    IF v_isarch AND EXISTS (SELECT 1 FROM part_export
                             WHERE parent_schema = v_schema AND parent_table = v_table AND partition_name = p_partition
                               AND format = p_format
                               AND (archive_table IS NULL
                                    OR RIGHT(target_uri, CHAR_LENGTH(v_ext) + 8) = CONCAT('.archive', v_ext))) THEN
      SET v_ext = CONCAT('.archive', v_ext);
    END IF;
    SET v_uri = CONCAT(SUBSTRING(p_target, 8), '_', v_safe, v_ext);
    SET v_stmt = CONCAT('SELECT * FROM ', v_src, ' INTO OUTFILE ', QUOTE(v_uri),
                        IF(p_format = 'csv',
                           ' FIELDS TERMINATED BY '','' OPTIONALLY ENCLOSED BY ''"'' LINES TERMINATED BY ''\\n''', ''));
  END IF;

  SET v_prev = (SELECT status FROM part_export
                 WHERE parent_schema = v_schema AND parent_table = v_table AND partition_name = p_partition
                   AND format = p_format);
  IF v_prev IS NOT NULL AND NOT p_overwrite THEN
    CALL _fail(CONCAT('manifest row exists for ', p_partition, ' (', p_format, ', ', v_prev, '): pass overwrite'));
  END IF;
  IF p_dry_run THEN
    CALL _log(p_id, 'export', 'dry_run', v_stmt, NULL);
    SET p_status = 'dry_run', p_msg = NULL;
  ELSE
    SET SESSION lock_wait_timeout = LEAST(GREATEST(v_lwt, 1), 3600);
    INSERT INTO part_export (parent_schema, parent_table, partition_name, archive_schema, archive_table, target_uri,
                             format, rows_table, rows_exported, status, error, started_at, finished_at)
    VALUES (v_schema, v_table, p_partition, v_aschema, v_archive, v_uri, p_format, NULL, NULL, 'exported', NULL,
            NOW(), NULL)
    ON DUPLICATE KEY UPDATE archive_schema = VALUES(archive_schema), archive_table = VALUES(archive_table),
                            target_uri = VALUES(target_uri), rows_table = NULL, rows_exported = NULL,
                            status = 'exported', error = NULL, started_at = NOW(), finished_at = NULL;
    SET v_errno = 0, v_emsg = NULL;
    BEGIN
      DECLARE EXIT HANDLER FOR SQLEXCEPTION
        GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_emsg = MESSAGE_TEXT;
      SET @partman_rows = NULL;
      SET @partman_q = CONCAT('SELECT COUNT(*) INTO @partman_rows FROM ', v_src);
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
      SET v_count = @partman_rows;
      SET @partman_q = v_stmt;
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      SET v_rows = ROW_COUNT();
      DEALLOCATE PREPARE partman_q;
    END;
    -- Runs after success and after failure; a failed PREPARE leaves nothing to deallocate, so errors are ignored.
    BEGIN
      DECLARE CONTINUE HANDLER FOR SQLEXCEPTION BEGIN END;
      DEALLOCATE PREPARE partman_q;
      SET @partman_q = NULL;
    END;
    SET SESSION lock_wait_timeout = v_old_lwt;
    IF v_errno <> 0 THEN
      SET p_status = 'failed', p_msg = CONCAT('errno ', v_errno, ': ', v_emsg);
    ELSEIF v_rows = v_count THEN
      SET p_status = 'verified', p_msg = NULL;
    ELSE
      SET p_status = 'failed', p_msg = CONCAT('row count mismatch: table ', v_count, ', exported ', v_rows);
    END IF;
    UPDATE part_export
       SET status = p_status, error = p_msg, rows_table = v_count, rows_exported = IF(v_errno = 0, v_rows, NULL),
           finished_at = NOW()
     WHERE parent_schema = v_schema AND parent_table = v_table AND partition_name = p_partition
       AND format = p_format;
    IF p_status = 'verified' THEN
      CALL _log(p_id, 'export', 'ok', v_stmt, CONCAT('verified: ', v_count, ' rows to ', v_uri));
    ELSE
      CALL _log(p_id, 'export', 'error', v_stmt, CONCAT(p_partition, ' not exported: ', p_msg));
    END IF;
  END IF;
END$$

DELIMITER ;
