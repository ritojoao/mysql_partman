DROP FUNCTION IF EXISTS _time_add;

DELIMITER $$

-- NULL when the result is past the DATETIME range: a warning (NULL result) in non-strict modes, error 1441
-- ("datetime field overflow") in strict mode; the handler makes both behave the same
CREATE FUNCTION _time_add(p_ts DATETIME, p_n BIGINT, p_unit VARCHAR(8)) RETURNS DATETIME
  DETERMINISTIC NO SQL
BEGIN
  DECLARE EXIT HANDLER FOR 1441, 1292 RETURN NULL;
  RETURN CASE p_unit
    WHEN 'SECOND' THEN p_ts + INTERVAL p_n SECOND
    WHEN 'MINUTE' THEN p_ts + INTERVAL p_n MINUTE
    WHEN 'HOUR'   THEN p_ts + INTERVAL p_n HOUR
    WHEN 'DAY'    THEN p_ts + INTERVAL p_n DAY
    WHEN 'WEEK'   THEN p_ts + INTERVAL p_n WEEK
    WHEN 'MONTH'  THEN p_ts + INTERVAL p_n MONTH
    WHEN 'YEAR'   THEN p_ts + INTERVAL p_n YEAR
  END;
END$$

DELIMITER ;
