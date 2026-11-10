DROP FUNCTION IF EXISTS _time_floor;

DELIMITER $$

-- Start of the period that contains p_ts. Weeks start on Monday.
-- Minute and hour intervals of p_n units align to multiples of the interval since midnight
-- ('15 minute' -> :00, :15, :30, :45; '6 hour' -> 00, 06, 12, 18); the caller guarantees
-- that the interval divides 1440 minutes. Day, week, month and year ignore p_n.
CREATE FUNCTION _time_floor(p_ts DATETIME, p_n BIGINT, p_unit VARCHAR(8)) RETURNS DATETIME
  DETERMINISTIC NO SQL
RETURN CASE p_unit
  WHEN 'MINUTE' THEN CAST(DATE(p_ts) AS DATETIME) + INTERVAL
    (HOUR(p_ts) * 60 + MINUTE(p_ts)) - (HOUR(p_ts) * 60 + MINUTE(p_ts)) MOD p_n MINUTE
  WHEN 'HOUR'   THEN CAST(DATE(p_ts) AS DATETIME) + INTERVAL
    (HOUR(p_ts) * 60 + MINUTE(p_ts)) - (HOUR(p_ts) * 60 + MINUTE(p_ts)) MOD (p_n * 60) MINUTE
  WHEN 'DAY'    THEN CAST(DATE(p_ts) AS DATETIME)
  WHEN 'WEEK'   THEN CAST(DATE(p_ts) - INTERVAL WEEKDAY(p_ts) DAY AS DATETIME)
  WHEN 'MONTH'  THEN CAST(DATE_FORMAT(p_ts, '%Y-%m-01') AS DATETIME)
  WHEN 'YEAR'   THEN CAST(DATE_FORMAT(p_ts, '%Y-01-01') AS DATETIME)
END$$

DELIMITER ;
