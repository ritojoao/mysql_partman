DROP FUNCTION IF EXISTS _time_name;

DELIMITER $$

-- Partition name from its lower bound: p20261110, p202611, p2026.
CREATE FUNCTION _time_name(p_lower DATETIME, p_unit VARCHAR(8)) RETURNS VARCHAR(64)
  DETERMINISTIC NO SQL
RETURN CONCAT('p', DATE_FORMAT(p_lower, CASE p_unit
  WHEN 'MONTH' THEN '%Y%m'
  WHEN 'YEAR'  THEN '%Y'
  ELSE '%Y%m%d'
END))$$

DELIMITER ;
