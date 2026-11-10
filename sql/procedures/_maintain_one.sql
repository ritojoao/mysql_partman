DROP PROCEDURE IF EXISTS _maintain_one;

DELIMITER $$

-- Premake, pmax check, retention and analyze for one managed table: _maintain_core, run in the time zone
-- of the table (part_config.time_zone, TIMESTAMP tables). The session time zone is restored afterwards,
-- also when the table fails.
--   p_analyze  1/0 or NULL = follow analyze_new_partition, then the setting
CREATE PROCEDURE _maintain_one(IN p_id INT UNSIGNED, IN p_analyze TINYINT, IN p_dry_run BOOL)
BEGIN
  DECLARE v_old_tz VARCHAR(64) DEFAULT @@SESSION.time_zone;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    CALL _tz_leave(v_old_tz);
    RESIGNAL;
  END;

  CALL _tz_enter(p_id);
  CALL _maintain_core(p_id, p_analyze, p_dry_run);
  CALL _tz_leave(v_old_tz);
END$$

DELIMITER ;
