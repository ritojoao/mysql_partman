DROP FUNCTION IF EXISTS _time_steps;

DELIMITER $$

-- Whole intervals of p_n units from p_last up to p_ts: the largest k >= 0 with
-- p_last + k * p_n units <= p_ts, or -1 when p_ts is before p_last. Month arithmetic is exact
-- because every step is computed from p_last, as maintenance does.
CREATE FUNCTION _time_steps(p_last DATETIME, p_ts DATETIME, p_n BIGINT, p_unit VARCHAR(8)) RETURNS BIGINT
  DETERMINISTIC NO SQL
BEGIN
  DECLARE v_k BIGINT;
  IF p_ts < p_last THEN
    RETURN -1;
  END IF;
  SET v_k = CASE p_unit
    WHEN 'SECOND' THEN TIMESTAMPDIFF(SECOND, p_last, p_ts)
    WHEN 'MINUTE' THEN TIMESTAMPDIFF(MINUTE, p_last, p_ts)
    WHEN 'HOUR'   THEN TIMESTAMPDIFF(HOUR, p_last, p_ts)
    WHEN 'DAY'    THEN TIMESTAMPDIFF(DAY, p_last, p_ts)
    WHEN 'WEEK'   THEN TIMESTAMPDIFF(WEEK, p_last, p_ts)
    WHEN 'MONTH'  THEN TIMESTAMPDIFF(MONTH, p_last, p_ts)
    WHEN 'YEAR'   THEN TIMESTAMPDIFF(YEAR, p_last, p_ts)
  END DIV p_n;
  WHILE _time_add(p_last, (v_k + 1) * p_n, p_unit) <= p_ts DO
    SET v_k = v_k + 1;
  END WHILE;
  WHILE v_k > 0 AND (_time_add(p_last, v_k * p_n, p_unit) IS NULL OR _time_add(p_last, v_k * p_n, p_unit) > p_ts) DO
    SET v_k = v_k - 1;
  END WHILE;
  RETURN v_k;
END$$

DELIMITER ;
