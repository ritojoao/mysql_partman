DROP PROCEDURE IF EXISTS _option_bool;

DELIMITER $$

-- Read a boolean key of a create_partition options object into p_out (1 or 0).
-- Missing key: p_default. Accepted: true/false and 0/1; with p_onoff also 'on'/'off'.
CREATE PROCEDURE _option_bool(IN p_options JSON, IN p_key VARCHAR(32), IN p_default TINYINT,
                              IN p_onoff BOOL, OUT p_out TINYINT)
BEGIN
  DECLARE v_val JSON;
  DECLARE v_type VARCHAR(16);
  DECLARE v_txt VARCHAR(16);

  SET p_out = p_default;
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', CONCAT('$.', p_key)) THEN
    SET v_val = JSON_EXTRACT(p_options, CONCAT('$.', p_key)),
        v_type = JSON_TYPE(v_val),
        v_txt = LOWER(LEFT(JSON_UNQUOTE(v_val), 16));
    IF v_type = 'BOOLEAN' OR (v_type = 'INTEGER' AND v_txt IN ('0', '1')) THEN
      SET p_out = v_txt IN ('true', '1');
    ELSEIF p_onoff AND v_type = 'STRING' AND v_txt IN ('on', 'off') THEN
      SET p_out = v_txt = 'on';
    ELSE
      CALL _fail(CONCAT('option ', p_key, ' must be ', IF(p_onoff, '''on'', ''off'', true, false, 1 or 0', 'true, false, 1 or 0')));
    END IF;
  END IF;
END$$

DELIMITER ;
