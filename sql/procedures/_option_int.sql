DROP PROCEDURE IF EXISTS _option_int;

DELIMITER $$

-- Read an integer key of an options object into p_out. Missing key: p_default. JSON null gives NULL when
-- p_nullable. Anything else, or a value outside p_min..p_max, raises "partman: option <key> must be ...".
CREATE PROCEDURE _option_int(IN p_options JSON, IN p_key VARCHAR(32), IN p_default BIGINT, IN p_min BIGINT,
                             IN p_max BIGINT, IN p_nullable BOOL, OUT p_out BIGINT)
BEGIN
  DECLARE v_val JSON;

  SET p_out = p_default;
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', CONCAT('$.', p_key)) THEN
    SET v_val = JSON_EXTRACT(p_options, CONCAT('$.', p_key));
    IF JSON_TYPE(v_val) = 'NULL' AND p_nullable THEN
      SET p_out = NULL;
    ELSEIF JSON_TYPE(v_val) = 'INTEGER' AND CAST(v_val AS SIGNED) BETWEEN p_min AND p_max THEN
      SET p_out = CAST(v_val AS SIGNED);
    ELSE
      CALL _fail(CONCAT('option ', p_key, ' must be an integer from ', p_min, ' to ', p_max, IF(p_nullable, ' or null', '')));
    END IF;
  END IF;
END$$

DELIMITER ;
