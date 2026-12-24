DROP PROCEDURE IF EXISTS export_pending;

DELIMITER $$

-- Export every archive table that has no verified manifest row yet, for one managed table or (NULL) for every managed
-- table with export_target set, with that table's export_target and export_format. It looks at archive tables only:
-- exporting a live partition is an explicit export_partition call. A manifest row of an earlier failed try is replaced.
-- Never drops anything. A failed export is logged (part_log, part_export) and does not stop the next ones.
-- Holds GET_LOCK('partman.maintenance') for the run (waits the setting schema_lock_wait seconds, then raises an error).
-- Result set and partman.partman_result, one row per export: action, statement, message ('verified' or the error).
CREATE PROCEDURE export_pending(IN p_table VARCHAR(261))
BEGIN
  DECLARE v_one INT UNSIGNED DEFAULT _config_id(p_table);
  DECLARE v_id, v_last INT UNSIGNED DEFAULT 0;
  DECLARE v_wait INT UNSIGNED DEFAULT 60;
  DECLARE v_setting VARCHAR(255) DEFAULT _setting('schema_lock_wait');
  DECLARE v_failed BOOL;
  DECLARE v_base BIGINT;
  DECLARE v_locked BOOL DEFAULT FALSE;
  DECLARE v_errno INT;
  DECLARE v_msg TEXT;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    IF v_locked THEN
      DO RELEASE_LOCK('partman.maintenance');
    END IF;
    RESIGNAL;
  END;

  IF p_table IS NOT NULL THEN
    IF v_one IS NULL THEN
      CALL _fail(CONCAT('not managed: ', p_table));
    END IF;
    IF COALESCE((SELECT export_target FROM part_config WHERE id = v_one), '') = '' THEN
      CALL _fail(CONCAT('export_target is not set for ', p_table));
    END IF;
  END IF;
  IF v_setting REGEXP '^[0-9]{1,18}$' THEN
    SET v_wait = LEAST(CAST(v_setting AS UNSIGNED), 3600);
  END IF;
  SET @partman_run_id = NULL;
  SET v_base = COALESCE((SELECT MAX(id) FROM part_log), 0);
  IF COALESCE(GET_LOCK('partman.maintenance', v_wait), 0) <> 1 THEN
    CALL _fail('a maintenance run or another manual operation holds the lock partman.maintenance; try again later');
  END IF;
  SET v_locked = TRUE;

  nxt: LOOP
    SET v_id = (SELECT MIN(id) FROM part_config
                 WHERE id > v_last AND COALESCE(export_target, '') <> '' AND (v_one IS NULL OR id = v_one));
    IF v_id IS NULL THEN
      LEAVE nxt;
    END IF;
    SET v_last = v_id;
    BEGIN
      -- One broken table must not stop the others.
      DECLARE EXIT HANDLER FOR SQLEXCEPTION
      BEGIN
        GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_msg = MESSAGE_TEXT;
        CALL _log(v_id, 'export', 'error', NULL, CONCAT('export failed: errno ', v_errno, ': ', v_msg));
      END;
      CALL _export_pending_core(v_id, FALSE, v_failed);
    END;
  END LOOP;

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
   WHERE id > v_base AND action = 'export' AND status IN ('ok', 'error') ORDER BY id;
  CALL _emit_result(NULL);
END$$

DELIMITER ;
