DROP FUNCTION IF EXISTS _time_to_bound;

DELIMITER $$

-- A DATETIME to the text of a partition bound for DDL (inverse of _bound_to_time), by partition method:
--   range_columns          a quoted literal, a date for a DATE column (p_ctype 'date')
--   range_unix_timestamp   UNIX_TIMESTAMP(p_t): p_t is local time in the current session time zone
--   range_int_epoch        seconds since 1970-01-01 00:00:00 UTC times the unit factor of p_epoch;
--                          p_t is UTC. Past the year 2262 nanoseconds overflow BIGINT and raise an error.
--   range_to_days          TO_DAYS(p_t), range_to_seconds TO_SECONDS(p_t), range_year YEAR(p_t)
--   range_columns_uuid7    X'<12 hex digits of the milliseconds since 1970-01-01 00:00:00 UTC, 20 zeros>':
--                          the smallest UUID of the instant p_t (UTC)
--   range_columns_uuid1    X'1<15 hex digits of the 100 ns intervals since 1582-10-15, 16 zeros>': the smallest
--                          time-swapped v1 UUID (UUID_TO_BIN(u, 1)) of the instant p_t (UTC)
--   range_columns_uuid7_text  QUOTE('xxxxxxxx-xxxx-0000-0000-000000000000'): the lowercase hex of the milliseconds
--                          since 1970-01-01 00:00:00 UTC, the smallest v7 text of the instant p_t (UTC)
--   range_columns_text     QUOTE(DATE_FORMAT(p_t, _text_format(p_epoch))): a quoted string, session time zone
CREATE FUNCTION _time_to_bound(p_t DATETIME, p_method VARCHAR(32), p_epoch VARCHAR(16), p_ctype VARCHAR(16))
  RETURNS VARCHAR(40)
  NOT DETERMINISTIC NO SQL
BEGIN
  DECLARE v_u BIGINT;
  DECLARE v_x VARCHAR(16);
  IF p_method = 'range_columns_custom' THEN
    -- the user function time_encoder is needed, which a function cannot call: use _encode_time_by
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'partman: range_columns_custom bounds come from _encode_time_by';
  ELSEIF p_method = 'range_unix_timestamp' THEN
    SET v_u = UNIX_TIMESTAMP(p_t);
    -- Past its upper limit UNIX_TIMESTAMP gives 0 on MySQL (year 3001 on 8.0.28 and later) and NULL on MariaDB
    -- (2038-01-19 before 11.5, 2106 from 11.5). MariaDB also gives NULL at or before the epoch: that is no error,
    -- the caller leaves out a bound that is NULL.
    IF COALESCE(v_u, 0) = 0 AND p_t > CAST('1971-01-01 00:00:00' AS DATETIME) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'partman: boundary is outside the range of UNIX_TIMESTAMP';
    END IF;
    RETURN CAST(v_u AS CHAR);
  ELSEIF p_method = 'range_int_epoch' THEN
    RETURN CAST(TIMESTAMPDIFF(SECOND, CAST('1970-01-01 00:00:00' AS DATETIME), p_t) * _epoch_factor(p_epoch) AS CHAR);
  ELSEIF p_method = 'range_to_days' THEN
    RETURN CAST(TO_DAYS(p_t) AS CHAR);
  ELSEIF p_method = 'range_to_seconds' THEN
    RETURN CAST(TO_SECONDS(p_t) AS CHAR);
  ELSEIF p_method = 'range_year' THEN
    RETURN CAST(YEAR(p_t) AS CHAR);
  ELSEIF p_method = 'range_columns_uuid7' THEN
    RETURN CONCAT('X''', LPAD(HEX(TIMESTAMPDIFF(SECOND, CAST('1970-01-01 00:00:00' AS DATETIME), p_t) * 1000), 12, '0'),
                  REPEAT('0', 20), '''');
  ELSEIF p_method = 'range_columns_uuid1' THEN
    -- time-swapped v1 (UUID_TO_BIN(u, 1)): '1', then 15 hex digits of the 60-bit count of 100 ns intervals
    -- since 1582-10-15, then 16 zeros
    RETURN CONCAT('X''1', LPAD(HEX((TIMESTAMPDIFF(SECOND, CAST('1970-01-01 00:00:00' AS DATETIME), p_t) + 12219292800) * 10000000), 15, '0'),
                  REPEAT('0', 16), '''');
  ELSEIF p_method = 'range_columns_uuid7_text' THEN
    SET v_x = LPAD(LOWER(HEX(TIMESTAMPDIFF(SECOND, CAST('1970-01-01 00:00:00' AS DATETIME), p_t) * 1000)), 12, '0');
    RETURN QUOTE(CONCAT(SUBSTRING(v_x, 1, 8), '-', SUBSTRING(v_x, 9, 4), '-0000-0000-000000000000'));
  ELSEIF p_method = 'range_columns_text' THEN
    RETURN QUOTE(DATE_FORMAT(p_t, _text_format(p_epoch)));
  END IF;
  RETURN _time_literal(p_t, p_ctype);
END$$

DELIMITER ;
