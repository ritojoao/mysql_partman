DROP FUNCTION IF EXISTS _time_literal;

DELIMITER $$

CREATE FUNCTION _time_literal(p_ts DATETIME, p_ctype VARCHAR(16)) RETURNS VARCHAR(32)
  DETERMINISTIC NO SQL
RETURN QUOTE(DATE_FORMAT(p_ts, IF(p_ctype = 'date', '%Y-%m-%d', '%Y-%m-%d %H:%i:%s')))$$

DELIMITER ;
