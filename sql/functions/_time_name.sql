DROP FUNCTION IF EXISTS _time_name;

DELIMITER $$

-- Partition name from its lower bound: p20261110, p202611, p2026, p20261110_130000 (hour, minute, second;
-- the last two digits are the seconds of the lower bound, 00 for hour and minute).
-- p_fmt is the table's datetime_string (a DATE_FORMAT pattern); NULL keeps the default per unit.
CREATE FUNCTION _time_name(p_lower DATETIME, p_unit VARCHAR(8), p_fmt VARCHAR(32)) RETURNS VARCHAR(64)
  DETERMINISTIC NO SQL
RETURN CONCAT('p', DATE_FORMAT(p_lower, IFNULL(p_fmt, CASE p_unit
  WHEN 'SECOND' THEN '%Y%m%d_%H%i%s'
  WHEN 'MINUTE' THEN '%Y%m%d_%H%i%s'
  WHEN 'HOUR'   THEN '%Y%m%d_%H%i%s'
  WHEN 'MONTH'  THEN '%Y%m'
  WHEN 'YEAR'   THEN '%Y'
  ELSE '%Y%m%d'
END)))$$

DELIMITER ;
