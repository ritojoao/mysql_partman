DROP FUNCTION IF EXISTS _time_now;

DELIMITER $$

-- The current time in the time of the partition bounds: UTC for integer epoch and UUIDv7 tables, the session
-- time zone otherwise (maintenance sets the table's time zone first).
CREATE FUNCTION _time_now(p_method VARCHAR(32)) RETURNS DATETIME
  NOT DETERMINISTIC NO SQL
RETURN IF(p_method IN ('range_int_epoch', 'range_columns_uuid7', 'range_columns_uuid1', 'range_columns_uuid7_text'),
          UTC_TIMESTAMP(), NOW())$$

DELIMITER ;
