DROP PROCEDURE IF EXISTS _decode_value;

DELIMITER $$

-- A value of the control column of managed table p_id, as text, to an instant (OUT p_t): what _value_to_time gives
-- for the method and epoch kept in part_config, or, for method range_columns_custom, what the function
-- part_config.time_decoder gives (see _decode_value_by). NULL for NULL.
-- This is the one place procedures decode a row value. It reads the configuration row: a table that is not in
-- part_config yet calls _decode_value_by with the method instead.
CREATE PROCEDURE _decode_value(IN p_id INT UNSIGNED, IN p_val VARCHAR(64), OUT p_t DATETIME)
BEGIN
  DECLARE v_pm VARCHAR(32);
  DECLARE v_epoch VARCHAR(16);
  DECLARE v_dec VARCHAR(140);

  SELECT partition_method, epoch, time_decoder
    INTO v_pm, v_epoch, v_dec
    FROM part_config WHERE id = p_id;
  IF v_pm IS NULL THEN
    CALL _fail(CONCAT('not managed: configuration id ', COALESCE(p_id, 'NULL')));
  END IF;

  CALL _decode_value_by(v_pm, v_epoch, v_dec, p_val, p_t);
END$$

DELIMITER ;
