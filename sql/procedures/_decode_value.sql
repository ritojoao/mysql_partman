DROP PROCEDURE IF EXISTS _decode_value;

DELIMITER $$

-- A value of the control column of managed table p_id, as text, to an instant (OUT p_t): what _value_to_time gives
-- for the method and epoch kept in part_config. NULL for NULL.
-- This is the one place procedures decode a row value, so a later step can add a decoder chosen by name (it needs
-- dynamic SQL, which a function cannot run). It reads the configuration row: a table that is not in part_config yet
-- cannot use it.
CREATE PROCEDURE _decode_value(IN p_id INT UNSIGNED, IN p_val VARCHAR(64), OUT p_t DATETIME)
BEGIN
  DECLARE v_pm VARCHAR(32);
  DECLARE v_epoch VARCHAR(16);

  SELECT partition_method, epoch
    INTO v_pm, v_epoch
    FROM part_config WHERE id = p_id;
  IF v_pm IS NULL THEN
    CALL _fail(CONCAT('not managed: configuration id ', COALESCE(p_id, 'NULL')));
  END IF;

  SET p_t = _value_to_time(p_val, v_pm, v_epoch);
END$$

DELIMITER ;
