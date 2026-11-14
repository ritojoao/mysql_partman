DROP PROCEDURE IF EXISTS _export_step;

DELIMITER $$

-- The cold tier step of one table in a maintenance run, after retention: _export_pending_core, then _export_warm_drop.
-- Does nothing without export_target. An error is logged (part_log, action 'export', status error) and does not
-- reach the caller, so the other tables and the next steps of the run go on. The session lock_wait_timeout is restored.
CREATE PROCEDURE _export_step(IN p_id INT UNSIGNED, IN p_dry_run BOOL)
step: BEGIN
  DECLARE v_lwt INT UNSIGNED;
  DECLARE v_old_lwt BIGINT DEFAULT @@SESSION.lock_wait_timeout;
  DECLARE v_failed BOOL DEFAULT FALSE;
  DECLARE v_errno INT;
  DECLARE v_msg TEXT;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_msg = MESSAGE_TEXT;
    SET SESSION lock_wait_timeout = v_old_lwt;
    CALL _log(p_id, 'export', 'error', NULL, CONCAT('cold tier step failed: errno ', v_errno, ': ', v_msg));
  END;

  IF COALESCE((SELECT export_target FROM part_config WHERE id = p_id), '') = '' THEN
    LEAVE step;
  END IF;
  -- a failed export is logged and the warm drop of the tables already verified still runs
  BEGIN
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
      GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_msg = MESSAGE_TEXT;
      SET SESSION lock_wait_timeout = v_old_lwt;
      CALL _log(p_id, 'export', 'error', NULL, CONCAT('export failed: errno ', v_errno, ': ', v_msg));
    END;
    CALL _export_pending_core(p_id, p_dry_run, v_failed);
  END;
  SET v_lwt = (SELECT lock_wait_timeout FROM part_config WHERE id = p_id);
  SET SESSION lock_wait_timeout = LEAST(GREATEST(COALESCE(v_lwt, 5), 1), 3600);
  CALL _export_warm_drop(p_id, p_dry_run, v_failed);
  SET SESSION lock_wait_timeout = v_old_lwt;
END$$

DELIMITER ;
