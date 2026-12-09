DROP PROCEDURE IF EXISTS record_export;

DELIMITER $$

-- Register an export made outside the server (bin/export_parquet.sh): it writes the manifest row of the partition and
-- format, and does not export or drop anything. The rows reported are compared with COUNT(*) of the source (the archive
-- table when it exists, else the live partition): equal = status verified, else failed with the difference.
-- Options (JSON):
--   rows    number of rows the client wrote (required, integer >= 0)
--   target  where the client wrote them (default part_config.export_target)
--   format  1 to 8 lower case letters or digits, for example parquet (default part_config.export_format)
-- A row of the same partition and format is replaced. Result set and partman.partman_result, one row:
-- action, statement (NULL), message ('verified' or the reason).
CREATE PROCEDURE record_export(IN p_table VARCHAR(261), IN p_partition VARCHAR(64), IN p_options JSON)
BEGIN
  DECLARE v_id INT UNSIGNED DEFAULT _config_id(p_table);
  DECLARE v_schema, v_table, v_aschema, v_archive VARCHAR(64);
  DECLARE v_target VARCHAR(512);
  DECLARE v_format VARCHAR(8);
  DECLARE v_src TEXT;
  DECLARE v_isarch BOOL;
  DECLARE v_type VARCHAR(32);
  DECLARE v_reported BIGINT UNSIGNED;
  DECLARE v_count BIGINT;
  DECLARE v_status VARCHAR(16);
  DECLARE v_err TEXT;
  DECLARE v_lwt INT UNSIGNED;
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE v_locked BOOL DEFAULT FALSE;
  DECLARE v_base BIGINT;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    SET SESSION lock_wait_timeout = v_old_lwt;
    IF v_locked THEN
      DO RELEASE_LOCK('partman.maintenance');
    END IF;
    RESIGNAL;
  END;

  IF v_id IS NULL THEN
    CALL _fail(CONCAT('not managed: ', COALESCE(p_table, 'NULL')));
  END IF;
  IF p_partition IS NULL OR p_partition = '' THEN
    CALL _fail('partition name is required');
  END IF;
  CALL _option_keys(p_options, 'target,format,rows');
  IF p_options IS NULL OR NOT JSON_CONTAINS_PATH(p_options, 'one', '$.rows') THEN
    CALL _fail('option rows is required');
  END IF;
  SET v_type = JSON_TYPE(JSON_EXTRACT(p_options, '$.rows'));
  IF v_type NOT IN ('INTEGER', 'UNSIGNED INTEGER') OR JSON_EXTRACT(p_options, '$.rows') < 0 THEN
    CALL _fail('option rows must be an integer >= 0');
  END IF;
  SET v_reported = JSON_EXTRACT(p_options, '$.rows');
  CALL _export_opts(v_id, p_options, FALSE, v_target, v_format);
  SELECT table_schema, table_name, lock_wait_timeout INTO v_schema, v_table, v_lwt FROM part_config WHERE id = v_id;
  SET v_lwt = LEAST(GREATEST(v_lwt, 1), 3600);
  CALL _export_source(v_id, p_partition, v_aschema, v_archive, v_src, v_isarch);

  SET @partman_run_id = NULL;
  SET v_base = COALESCE((SELECT MAX(id) FROM part_log), 0);
  IF COALESCE(GET_LOCK('partman.maintenance', v_lwt), 0) <> 1 THEN
    CALL _fail('a maintenance run or another manual operation holds the lock partman.maintenance; try again later');
  END IF;
  SET v_locked = TRUE;
  SET SESSION lock_wait_timeout = v_lwt;
  SET @partman_rows = NULL;
  SET @partman_q = CONCAT('SELECT COUNT(*) INTO @partman_rows FROM ', v_src);
  PREPARE partman_q FROM @partman_q;
  EXECUTE partman_q;
  DEALLOCATE PREPARE partman_q;
  SET v_count = @partman_rows;
  SET SESSION lock_wait_timeout = v_old_lwt;

  IF v_count = v_reported THEN
    SET v_status = 'verified', v_err = NULL;
  ELSE
    SET v_status = 'failed', v_err = CONCAT('row count mismatch: table ', v_count, ', client reported ', v_reported);
  END IF;
  INSERT INTO part_export (parent_schema, parent_table, partition_name, archive_schema, archive_table, target_uri,
                           format, rows_table, rows_exported, status, error, started_at, finished_at)
  VALUES (v_schema, v_table, p_partition, v_aschema, v_archive, v_target, v_format, v_count, v_reported, v_status,
          v_err, NOW(), NOW())
  ON DUPLICATE KEY UPDATE archive_schema = VALUES(archive_schema), archive_table = VALUES(archive_table),
                          target_uri = VALUES(target_uri), rows_table = VALUES(rows_table),
                          rows_exported = VALUES(rows_exported), status = VALUES(status), error = VALUES(error),
                          started_at = VALUES(started_at), finished_at = VALUES(finished_at);
  IF v_status = 'verified' THEN
    CALL _log(v_id, 'export', 'ok', NULL, CONCAT('recorded: ', v_count, ' rows of ', p_partition, ' as ', v_format, ' at ', v_target));
  ELSE
    CALL _log(v_id, 'export', 'error', NULL, CONCAT(p_partition, ' not verified: ', v_err));
  END IF;
  DO RELEASE_LOCK('partman.maintenance');
  SET v_locked = FALSE;

  DROP TEMPORARY TABLE IF EXISTS partman_result;
  CREATE TEMPORARY TABLE partman_result (
    action    VARCHAR(32) NOT NULL,
    statement LONGTEXT NULL,
    message   TEXT NULL
  );
  INSERT INTO partman_result
  SELECT action, statement, IF(status = 'ok', 'verified', message) FROM part_log
   WHERE id > v_base AND config_id = v_id AND action = 'export' AND status IN ('ok', 'error') ORDER BY id;
  CALL _emit_result(NULL);
END$$

DELIMITER ;
