DROP FUNCTION IF EXISTS _value_to_time;

DELIMITER $$

-- A value of the control column, as text, to a DATETIME in the time of the partition bounds (see
-- _bound_to_time): DATE, DATETIME and TIMESTAMP values are cut to whole seconds, integer epoch values are
-- converted to UTC, a UUIDv7 (as 32 hex digits, HEX(col)) gives the time of its 48-bit millisecond prefix (UTC).
-- NULL for NULL, and for method range_columns_custom, which needs the user function time_decoder: procedures
-- use _decode_value_by.
CREATE FUNCTION _value_to_time(p_val VARCHAR(64), p_method VARCHAR(32), p_epoch VARCHAR(16)) RETURNS DATETIME
  DETERMINISTIC NO SQL
RETURN CASE
  WHEN p_val IS NULL OR p_method = 'range_columns_custom' THEN NULL
  WHEN p_method = 'range_int_epoch' THEN
    TIMESTAMPADD(SECOND, CAST(p_val AS SIGNED) DIV _epoch_factor(p_epoch), CAST('1970-01-01 00:00:00' AS DATETIME))
  WHEN p_method = 'range_columns_uuid7' THEN
    TIMESTAMPADD(SECOND, CAST(CONV(LEFT(p_val, 12), 16, 10) AS UNSIGNED) DIV 1000, CAST('1970-01-01 00:00:00' AS DATETIME))
  WHEN p_method = 'range_columns_uuid1' THEN
    TIMESTAMPADD(SECOND, CAST(CONV(SUBSTRING(p_val, 2, 15), 16, 10) AS UNSIGNED) DIV 10000000 - 12219292800,
                 CAST('1970-01-01 00:00:00' AS DATETIME))
  WHEN p_method = 'range_columns_uuid7_text' THEN
    TIMESTAMPADD(SECOND, CAST(CONV(CONCAT(SUBSTRING(p_val, 1, 8), SUBSTRING(p_val, 10, 4)), 16, 10) AS UNSIGNED) DIV 1000,
                 CAST('1970-01-01 00:00:00' AS DATETIME))
  WHEN p_method = 'range_columns_text' THEN STR_TO_DATE(p_val, _text_format(p_epoch))
  ELSE CAST(LEFT(p_val, 19) AS DATETIME)
END$$

DELIMITER ;
