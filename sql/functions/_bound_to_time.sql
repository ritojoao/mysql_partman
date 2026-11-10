DROP FUNCTION IF EXISTS _bound_to_time;

DELIMITER $$

-- A partition bound as stored (information_schema.PARTITIONS.PARTITION_DESCRIPTION) to a DATETIME,
-- by partition method. NULL for MAXVALUE and for NULL.
--   range_columns          '2026-11-10 00:00:00' or '2026-11-10' (with the quotes): the literal itself
--   range_unix_timestamp   an integer, UNIX_TIMESTAMP of the boundary: the local time of the session
--                          time zone (or of p_tz when given; converting needs CONVERT_TZ data for names)
--   range_int_epoch        an integer count of p_epoch units since 1970-01-01 00:00:00 UTC: the UTC time
--                          (sub-second units are cut to whole seconds)
-- Inverse of _time_to_bound.
CREATE FUNCTION _bound_to_time(p_desc VARCHAR(64), p_method VARCHAR(32), p_epoch VARCHAR(16), p_tz VARCHAR(64))
  RETURNS DATETIME
  NOT DETERMINISTIC NO SQL
RETURN CASE
  WHEN p_desc IS NULL OR p_desc = 'MAXVALUE' THEN NULL
  WHEN p_method = 'range_unix_timestamp' THEN
    IF(p_tz IS NULL OR p_tz = @@SESSION.time_zone,
       FROM_UNIXTIME(CAST(p_desc AS SIGNED)),
       CONVERT_TZ(FROM_UNIXTIME(CAST(p_desc AS SIGNED)), @@SESSION.time_zone, p_tz))
  WHEN p_method = 'range_int_epoch' THEN
    TIMESTAMPADD(SECOND, CAST(p_desc AS SIGNED) DIV _epoch_factor(p_epoch), CAST('1970-01-01 00:00:00' AS DATETIME))
  ELSE CAST(TRIM(BOTH '''' FROM p_desc) AS DATETIME)
END$$

DELIMITER ;
