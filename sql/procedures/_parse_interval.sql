DROP PROCEDURE IF EXISTS _parse_interval;

DELIMITER $$

-- '1 day' -> (1, 'DAY'); '100000' with type id -> (100000, 'ID').
CREATE PROCEDURE _parse_interval(IN p_type VARCHAR(8), IN p_text VARCHAR(32),
                                 OUT p_n BIGINT, OUT p_unit VARCHAR(8))
BEGIN
  DECLARE v_text VARCHAR(32) DEFAULT LOWER(TRIM(p_text));
  SET p_n = NULL, p_unit = NULL;
  IF p_type = 'id' THEN
    IF v_text REGEXP '^[0-9]{1,18}$' THEN
      SET p_n = CAST(v_text AS UNSIGNED), p_unit = 'ID';
    END IF;
  ELSE
    SET v_text = CASE v_text
      WHEN 'hourly'  THEN '1 hour'
      WHEN 'daily'   THEN '1 day'
      WHEN 'weekly'  THEN '1 week'
      WHEN 'monthly' THEN '1 month'
      WHEN 'quarterly' THEN '3 month'
      WHEN 'yearly'  THEN '1 year'
      ELSE v_text
    END;
    IF v_text REGEXP '^[0-9]{1,15} +(second|minute|hour|day|week|month|year)s?$' THEN
      SET p_n = CAST(SUBSTRING_INDEX(v_text, ' ', 1) AS UNSIGNED),
          p_unit = UPPER(TRIM(TRAILING 's' FROM SUBSTRING_INDEX(v_text, ' ', -1)));
    END IF;
  END IF;
  IF p_n IS NULL OR p_n = 0 THEN
    CALL _fail(CONCAT('invalid ', COALESCE(p_type, '?'), ' interval: ', COALESCE(p_text, 'NULL')));
  END IF;
END$$

DELIMITER ;
