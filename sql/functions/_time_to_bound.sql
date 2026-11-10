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
--   range_columns_text     QUOTE(DATE_FORMAT(p_t, _text_format(p_epoch))): a quoted string, session time zone
CREATE FUNCTION _time_to_bound(p_t DATETIME, p_method VARCHAR(32), p_epoch VARCHAR(16), p_ctype VARCHAR(16))
  RETURNS VARCHAR(40)
  NOT DETERMINISTIC NO SQL
BEGIN
  DECLARE v_u BIGINT;
  IF p_method = 'range_unix_timestamp' THEN
    SET v_u = UNIX_TIMESTAMP(p_t);
    -- UNIX_TIMESTAMP gives 0 outside its range (1970 to 3001 on 8.0.28 and later)
    IF v_u = 0 AND p_t > CAST('1971-01-01 00:00:00' AS DATETIME) THEN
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
  ELSEIF p_method = 'range_columns_text' THEN
    RETURN QUOTE(DATE_FORMAT(p_t, _text_format(p_epoch)));
  END IF;
  RETURN _time_literal(p_t, p_ctype);
END$$

DELIMITER ;
