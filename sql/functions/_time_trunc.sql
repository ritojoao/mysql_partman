DROP FUNCTION IF EXISTS _time_trunc;

DELIMITER $$

-- Start of the calendar day, week (Monday), month, quarter or year that contains p_ts.
-- Used by date_trunc_interval to align the first boundary of a new table.
CREATE FUNCTION _time_trunc(p_ts DATETIME, p_unit VARCHAR(8)) RETURNS DATETIME
  DETERMINISTIC NO SQL
RETURN CASE p_unit
  WHEN 'DAY'     THEN CAST(DATE(p_ts) AS DATETIME)
  WHEN 'WEEK'    THEN CAST(DATE(p_ts) - INTERVAL WEEKDAY(p_ts) DAY AS DATETIME)
  WHEN 'MONTH'   THEN CAST(DATE_FORMAT(p_ts, '%Y-%m-01') AS DATETIME)
  WHEN 'QUARTER' THEN CAST(CONCAT(YEAR(p_ts), '-', LPAD(QUARTER(p_ts) * 3 - 2, 2, '0'), '-01') AS DATETIME)
  WHEN 'YEAR'    THEN CAST(DATE_FORMAT(p_ts, '%Y-01-01') AS DATETIME)
END$$

DELIMITER ;
