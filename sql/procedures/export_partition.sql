DROP PROCEDURE IF EXISTS export_partition;

DELIMITER $$

-- Export one partition to the cold tier (docs/design_tiered_storage.md). The source is the archive table of the
-- partition when it exists, else the live partition. Aurora MySQL: SELECT ... INTO OUTFILE S3 (target s3-<region>://bucket/prefix,
-- object <prefix>_<partition>); MySQL and MariaDB: SELECT ... INTO OUTFILE (target file:///dir/prefix, file
-- /dir/prefix_<partition>.csv or .txt, inside secure_file_priv). Never drops anything.
-- Options (JSON, all optional):
--   target     where to write; default part_config.export_target
--   format     csv or text; default part_config.export_format
--   dry_run    true = return the statement, write nothing, leave the manifest alone
--   overwrite  true = replace the manifest row of this partition and format (S3: OVERWRITE ON); default false: refused
-- The rows are counted first and compared with ROW_COUNT() of the export: equal = status verified in part_export,
-- else (or on a server error, for example a missing privilege) status failed with the error; nothing else changes.
-- A failed export is not an error of this call: read part_export or the result.
-- Result set and partman.partman_result, one row: action, statement, message (the error text when failed, else
-- 'verified' or NULL for a dry run).
CREATE PROCEDURE export_partition(IN p_table VARCHAR(261), IN p_partition VARCHAR(64), IN p_options JSON)
BEGIN
  DECLARE v_id INT UNSIGNED DEFAULT _config_id(p_table);
  DECLARE v_target VARCHAR(512);
  DECLARE v_format VARCHAR(8);
  DECLARE v_dry, v_over TINYINT;
  DECLARE v_status VARCHAR(16);
  DECLARE v_msg TEXT;
  DECLARE v_lwt INT UNSIGNED;
  DECLARE v_base BIGINT;
  DECLARE v_locked BOOL DEFAULT FALSE;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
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
  CALL _option_keys(p_options, 'target,format,dry_run,overwrite');
  CALL _option_bool(p_options, 'dry_run', 0, FALSE, v_dry);
  CALL _option_bool(p_options, 'overwrite', 0, FALSE, v_over);
  CALL _export_opts(v_id, p_options, TRUE, v_target, v_format);
  SET v_lwt = LEAST(GREATEST((SELECT lock_wait_timeout FROM part_config WHERE id = v_id), 1), 3600);

  SET @partman_run_id = NULL;
  SET v_base = COALESCE((SELECT MAX(id) FROM part_log), 0);
  IF NOT v_dry THEN
    IF COALESCE(GET_LOCK('partman.maintenance', v_lwt), 0) <> 1 THEN
      CALL _fail('a maintenance run or another manual operation holds the lock partman.maintenance; try again later');
    END IF;
    SET v_locked = TRUE;
  END IF;
  CALL _export_one(v_id, p_partition, v_target, v_format, v_dry, v_over, v_status, v_msg);
  IF v_locked THEN
    DO RELEASE_LOCK('partman.maintenance');
    SET v_locked = FALSE;
  END IF;

  DROP TEMPORARY TABLE IF EXISTS partman_result;
  CREATE TEMPORARY TABLE partman_result (
    action    VARCHAR(32) NOT NULL,
    statement LONGTEXT NULL,
    message   TEXT NULL
  );
  INSERT INTO partman_result
  SELECT action, statement, IF(status = 'ok', 'verified', message) FROM part_log
   WHERE id > v_base AND config_id = v_id AND action = 'export' AND status IN ('ok', 'dry_run', 'error') ORDER BY id;
  CALL _emit_result(NULL);
END$$

DELIMITER ;
