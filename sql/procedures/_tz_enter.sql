DROP PROCEDURE IF EXISTS _tz_enter;

DELIMITER $$

-- Make the session time zone the one the boundaries of managed table p_id were computed in
-- (part_config.time_zone, set for TIMESTAMP tables; NULL leaves the session alone). The caller keeps
-- @@SESSION.time_zone in a variable first and leaves with _tz_leave on every way out, errors included:
--   DECLARE v_old_tz VARCHAR(64) DEFAULT @@SESSION.time_zone;
--   DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN CALL _tz_leave(v_old_tz); RESIGNAL; END;
-- While the zone is switched, @partman_orig_tz holds the caller's zone: _log and maintenance_last_run
-- write their times in it, so part_log and part_config stay in the zone of whoever reads them.
-- An unknown zone name (time zone tables not loaded) raises MySQL error 1298.
CREATE PROCEDURE _tz_enter(IN p_id INT UNSIGNED)
BEGIN
  DECLARE v_tz VARCHAR(64) DEFAULT (SELECT time_zone FROM part_config WHERE id = p_id);
  IF v_tz IS NOT NULL AND v_tz <> @@SESSION.time_zone THEN
    SET @partman_orig_tz = @@SESSION.time_zone;
    SET SESSION time_zone = v_tz;
  ELSE
    SET @partman_orig_tz = NULL;
  END IF;
END$$

DELIMITER ;
