DROP FUNCTION IF EXISTS _bound_to_time;

DELIMITER $$

-- A partition bound as stored (information_schema.PARTITIONS.PARTITION_DESCRIPTION) to a DATETIME,
-- by partition method. NULL for MAXVALUE and for NULL.
--   range_columns          '2026-11-10 00:00:00' or '2026-11-10' (with the quotes): the literal itself
--   range_unix_timestamp   an integer, UNIX_TIMESTAMP of the boundary: the local time of the session
--                          time zone (or of p_tz when given; converting needs CONVERT_TZ data for names)
--   range_int_epoch        an integer count of p_epoch units since 1970-01-01 00:00:00 UTC: the UTC time
--                          (sub-second units are cut to whole seconds)
--   range_to_days          an integer, TO_DAYS of the boundary: midnight of that day
--   range_to_seconds       an integer, TO_SECONDS of the boundary
--   range_year             an integer, a year: the 1st of January of that year
--   range_columns_uuid7    the smallest UUID of the boundary instant, as MySQL renders a BINARY(16) literal
--                          ('_binary 0x019B...' or 'X''019B...''' by version): the first 48 bits are the
--                          milliseconds since 1970-01-01 00:00:00 UTC, the UTC time (cut to whole seconds)
--   range_columns_uuid1    the smallest time-swapped v1 UUID (UUID_TO_BIN(u, 1)) of the boundary instant, rendered as
--                          for uuid7: hex digit 1 is the version, the next 15 are the 100 ns intervals since
--                          1582-10-15 (UTC, cut to whole seconds)
--   range_columns_uuid7_text  '019b...-xxxx-0000-0000-000000000000' (with the quotes): the lowercase v7 text, the
--                          first 12 hex digits are the milliseconds since 1970-01-01 00:00:00 UTC
--   range_columns_text     '2026-11-10 00:00:00' and the like (with the quotes): a string in the format that
--                          _text_format gives for the key in p_epoch (text_<format>), the session time zone
--   range_columns_custom   NULL: the user function time_decoder is needed, which a function cannot call; procedures
--                          use _decode_value_by (_decode_bounds for a whole table)
-- Inverse of _time_to_bound.
CREATE FUNCTION _bound_to_time(p_desc VARCHAR(80), p_method VARCHAR(32), p_epoch VARCHAR(16), p_tz VARCHAR(64))
  RETURNS DATETIME
  NOT DETERMINISTIC NO SQL
RETURN CASE
  WHEN p_desc IS NULL OR p_desc = 'MAXVALUE' OR p_method = 'range_columns_custom' THEN NULL
  WHEN p_method = 'range_unix_timestamp' THEN
    IF(p_tz IS NULL OR p_tz = @@SESSION.time_zone,
       FROM_UNIXTIME(CAST(p_desc AS SIGNED)),
       CONVERT_TZ(FROM_UNIXTIME(CAST(p_desc AS SIGNED)), @@SESSION.time_zone, p_tz))
  WHEN p_method = 'range_int_epoch' THEN
    TIMESTAMPADD(SECOND, CAST(p_desc AS SIGNED) DIV _epoch_factor(p_epoch), CAST('1970-01-01 00:00:00' AS DATETIME))
  WHEN p_method = 'range_to_days' THEN
    CAST(FROM_DAYS(CAST(p_desc AS SIGNED)) AS DATETIME)
  WHEN p_method = 'range_to_seconds' THEN
    TIMESTAMPADD(SECOND, CAST(p_desc AS SIGNED) MOD 86400, CAST(FROM_DAYS(CAST(p_desc AS SIGNED) DIV 86400) AS DATETIME))
  WHEN p_method = 'range_year' THEN
    CAST(CONCAT(LPAD(CAST(p_desc AS SIGNED), 4, '0'), '-01-01 00:00:00') AS DATETIME)
  WHEN p_method = 'range_columns_uuid7' THEN
    TIMESTAMPADD(SECOND,
                 CAST(CONV(SUBSTRING(REGEXP_REPLACE(p_desc, '^(_binary )?(0[xX]|[xX]'')', ''), 1, 12), 16, 10) AS UNSIGNED) DIV 1000,
                 CAST('1970-01-01 00:00:00' AS DATETIME))
  WHEN p_method = 'range_columns_uuid1' THEN
    TIMESTAMPADD(SECOND,
                 CAST(CONV(SUBSTRING(REGEXP_REPLACE(p_desc, '^(_binary )?(0[xX]|[xX]'')', ''), 2, 15), 16, 10) AS UNSIGNED) DIV 10000000 - 12219292800,
                 CAST('1970-01-01 00:00:00' AS DATETIME))
  WHEN p_method = 'range_columns_uuid7_text' THEN
    TIMESTAMPADD(SECOND,
                 CAST(CONV(CONCAT(SUBSTRING_INDEX(TRIM(BOTH '''' FROM p_desc), '-', 1),
                                  SUBSTRING(SUBSTRING_INDEX(TRIM(BOTH '''' FROM p_desc), '-', 2), 10, 4)), 16, 10) AS UNSIGNED) DIV 1000,
                 CAST('1970-01-01 00:00:00' AS DATETIME))
  WHEN p_method = 'range_columns_text' THEN
    STR_TO_DATE(TRIM(BOTH '''' FROM p_desc), _text_format(p_epoch))
  ELSE CAST(TRIM(BOTH '''' FROM p_desc) AS DATETIME)
END$$

DELIMITER ;
