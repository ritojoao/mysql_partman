DROP PROCEDURE IF EXISTS _exec;

DELIMITER $$

-- Run one DDL statement, retrying on lock wait timeout and deadlock.
-- The caller sets lock_wait_timeout. Every attempt is logged. p_msg is NULL when p_ok.
CREATE PROCEDURE _exec(IN p_id INT UNSIGNED, IN p_action VARCHAR(32), IN p_sql LONGTEXT,
                       IN p_dry_run BOOL, OUT p_ok BOOL, OUT p_msg TEXT)
BEGIN
  DECLARE v_try INT UNSIGNED DEFAULT 0;
  DECLARE v_errno INT DEFAULT 0;
  DECLARE v_retries INT UNSIGNED;
  DECLARE v_sleep INT UNSIGNED;

  SET p_ok = FALSE, p_msg = NULL;
  -- Capped so a typo cannot stall the run: at most 100 retries, at most 3600 s between two attempts.
  SET v_retries = LEAST(COALESCE((SELECT lock_retries FROM part_config WHERE id = p_id), 3), 100),
      v_sleep = LEAST(COALESCE((SELECT lock_retry_sleep FROM part_config WHERE id = p_id), 2), 3600);

  IF p_dry_run THEN
    CALL _log(p_id, p_action, 'dry_run', p_sql, NULL);
    SET p_ok = TRUE;
  ELSE
    attempt: LOOP
      SET v_try = v_try + 1, v_errno = 0, p_msg = NULL;
      BEGIN
        DECLARE EXIT HANDLER FOR SQLEXCEPTION
          GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, p_msg = MESSAGE_TEXT;
        SET @partman_ddl = p_sql;
        PREPARE partman_ddl FROM @partman_ddl;
        EXECUTE partman_ddl;
      END;
      -- Runs after success and after failure; a failed PREPARE leaves nothing to deallocate, so errors are ignored.
      BEGIN
        DECLARE CONTINUE HANDLER FOR SQLEXCEPTION BEGIN END;
        DEALLOCATE PREPARE partman_ddl;
        SET @partman_ddl = NULL;
      END;
      IF v_errno = 0 THEN
        CALL _log(p_id, p_action, 'ok', p_sql, NULL);
        SET p_ok = TRUE;
        LEAVE attempt;
      ELSEIF v_errno IN (1205, 1213) AND v_try <= v_retries THEN
        CALL _log(p_id, p_action, 'retry', p_sql, CONCAT('attempt ', v_try, ', errno ', v_errno, ': ', p_msg));
        DO SLEEP(v_sleep);
      ELSE
        CALL _log(p_id, p_action, 'error', p_sql, CONCAT('attempt ', v_try, ', errno ', v_errno, ': ', p_msg));
        LEAVE attempt;
      END IF;
    END LOOP;
  END IF;
END$$

DELIMITER ;
