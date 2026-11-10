DROP PROCEDURE IF EXISTS _tz_leave;

DELIMITER $$

-- Undo _tz_enter: back to the session time zone the caller saved.
CREATE PROCEDURE _tz_leave(IN p_old VARCHAR(64))
BEGIN
  SET SESSION time_zone = p_old;
  SET @partman_orig_tz = NULL;
END$$

DELIMITER ;
