DROP FUNCTION IF EXISTS _time_now;

DELIMITER $$

-- The current time in the time of the partition bounds: UTC for integer epoch tables, the session
-- time zone otherwise (maintenance sets the table's time zone first).
CREATE FUNCTION _time_now(p_method VARCHAR(32)) RETURNS DATETIME
  NOT DETERMINISTIC NO SQL
RETURN IF(p_method = 'range_int_epoch', UTC_TIMESTAMP(), NOW())$$

DELIMITER ;
