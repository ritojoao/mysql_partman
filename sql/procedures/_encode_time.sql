DROP PROCEDURE IF EXISTS _encode_time;

DELIMITER $$

-- An instant p_t to the text of a partition bound of managed table p_id (OUT p_txt): what _time_to_bound gives for
-- the method, epoch and control type kept in part_config, or, for method range_columns_custom, what the function
-- part_config.time_encoder gives (see _encode_time_by). NULL for a NULL instant on the methods that return NULL.
-- This is the one place procedures encode bounds. It reads the configuration row: a table that is not in part_config
-- yet calls _encode_time_by with the method instead.
CREATE PROCEDURE _encode_time(IN p_id INT UNSIGNED, IN p_t DATETIME, OUT p_txt VARCHAR(40))
BEGIN
  DECLARE v_pm VARCHAR(32);
  DECLARE v_epoch, v_ctype VARCHAR(16);
  DECLARE v_enc VARCHAR(140);

  SELECT partition_method, epoch, LEFT(control_type, 16), time_encoder
    INTO v_pm, v_epoch, v_ctype, v_enc
    FROM part_config WHERE id = p_id;
  IF v_pm IS NULL THEN
    CALL _fail(CONCAT('not managed: configuration id ', COALESCE(p_id, 'NULL')));
  END IF;

  CALL _encode_time_by(v_pm, v_epoch, v_ctype, v_enc, p_t, p_txt);
END$$

DELIMITER ;
