DROP PROCEDURE IF EXISTS show_partition_name;

DELIMITER $$

-- The partition that holds p_value, or would hold it by the naming rule when it does not exist yet:
--   partition_name, lower_bound, upper_bound, partition_exists   (also in partman.partman_result)
-- p_value is a date or datetime string for a time table (local time of a TIMESTAMP table's time zone, UTC for
-- epoch tables), an integer for an id table. On a TIMESTAMP table the value is matched by the instant the server
-- stores it at, so a local time that does not exist (spring gap) names the partition that starts after the gap, and
-- a time of the repeated autumn hour names the partition of its first instant. A value before the
-- last bound belongs to an existing partition (the first one has no lower bound: NULL). A value in the
-- range of pmax gets the next partition on the grid that continues from the last bound, the one
-- create_partition_time and create_partition_id would create; partition_exists is then 0.
CREATE PROCEDURE show_partition_name(IN p_table VARCHAR(261), IN p_value VARCHAR(64))
BEGIN
  DECLARE v_id INT UNSIGNED DEFAULT _config_id(p_table);
  DECLARE v_ptype, v_unit VARCHAR(8);
  DECLARE v_interval VARCHAR(32);
  DECLARE v_ctype, v_epoch VARCHAR(16);
  DECLARE v_pm VARCHAR(32);
  DECLARE v_name VARCHAR(64);
  DECLARE v_lo, v_hi VARCHAR(40);
  DECLARE v_b_lo, v_b_hi VARCHAR(40);
  DECLARE v_exists TINYINT DEFAULT 0;
  DECLARE v_n, v_k, v_i, v_i_last, v_i_lo, v_u BIGINT;
  DECLARE v_t, v_t_last, v_t_lo, v_t_hi DATETIME;
  DECLARE v_fmt, v_dts VARCHAR(32);
  DECLARE v_old_tz VARCHAR(64) DEFAULT @@SESSION.time_zone;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    CALL _tz_leave(v_old_tz);
    RESIGNAL;
  END;

  IF v_id IS NULL THEN
    CALL _fail(CONCAT('not managed: ', COALESCE(p_table, 'NULL')));
  END IF;
  SELECT partition_type, partition_interval, control_type, datetime_string, partition_method, epoch
    INTO v_ptype, v_interval, v_ctype, v_dts, v_pm, v_epoch
    FROM part_config WHERE id = v_id;
  CALL _parse_interval(v_ptype, v_interval, v_n, v_unit);
  SET v_fmt = IF(v_ctype = 'date', '%Y-%m-%d', '%Y-%m-%d %H:%i:%s');

  IF v_ptype = 'time' THEN
    BEGIN
      DECLARE EXIT HANDLER FOR SQLEXCEPTION
        CALL _fail('value is not a valid date or datetime');
      SET v_t = CAST(p_value AS DATETIME);
    END;
    IF v_t IS NULL THEN
      CALL _fail('value is not a valid date or datetime');
    END IF;
  ELSE
    IF p_value IS NULL OR p_value NOT REGEXP '^-?[0-9]{1,18}$' THEN
      CALL _fail('value is not an integer');
    END IF;
    SET v_i = CAST(p_value AS SIGNED);
  END IF;

  CALL _tz_enter(v_id);
  CALL _bounds(v_id, 0);
  IF (SELECT COUNT(*) FROM _partition_bounds WHERE NOT is_pmax) < 1 THEN
    CALL _fail('unexpected layout: no partition before pmax');
  END IF;

  IF v_ptype = 'time' THEN
    IF v_pm = 'range_unix_timestamp' THEN
      SET v_u = UNIX_TIMESTAMP(v_t);
      SELECT name, lower_text, upper_text INTO v_name, v_lo, v_hi
        FROM _partition_bounds
       WHERE NOT is_pmax AND (lower_u IS NULL OR lower_u <= v_u) AND v_u < upper_u;
    ELSE
      SELECT name, lower_text, upper_text INTO v_name, v_lo, v_hi
        FROM _partition_bounds
       WHERE NOT is_pmax AND (lower_t IS NULL OR lower_t <= v_t) AND v_t < upper_t;
    END IF;
    IF v_name IS NOT NULL THEN
      SET v_exists = 1;
    ELSE
      SET v_t_last = (SELECT MAX(upper_t) FROM _partition_bounds WHERE NOT is_pmax),
          v_k = _time_steps(v_t_last, v_t, v_n, v_unit),
          v_t_lo = _time_add(v_t_last, v_k * v_n, v_unit),
          v_t_hi = _time_add(v_t_last, (v_k + 1) * v_n, v_unit),
          v_name = _time_name(v_t_lo, v_unit, v_dts),
          v_lo = DATE_FORMAT(v_t_lo, v_fmt),
          v_hi = DATE_FORMAT(v_t_hi, v_fmt);
      IF v_t_lo IS NULL OR v_t_hi IS NULL THEN
        CALL _fail('partition boundary is past the supported DATETIME range');
      END IF;
      -- A step with the same bound at both ends (the hour skipped in spring) is never created: the value
      -- belongs to the next step that has a width
      CALL _encode_time(v_id, v_t_lo, v_b_lo);
      CALL _encode_time(v_id, v_t_hi, v_b_hi);
      WHILE v_b_lo = v_b_hi DO
        SET v_k = v_k + 1,
            v_t_lo = _time_add(v_t_last, v_k * v_n, v_unit),
            v_t_hi = _time_add(v_t_last, (v_k + 1) * v_n, v_unit);
        IF v_t_lo IS NULL OR v_t_hi IS NULL THEN
          CALL _fail('partition boundary is past the supported DATETIME range');
        END IF;
        CALL _encode_time(v_id, v_t_lo, v_b_lo);
        CALL _encode_time(v_id, v_t_hi, v_b_hi);
      END WHILE;
      SET v_name = _time_name(v_t_lo, v_unit, v_dts),
          v_lo = DATE_FORMAT(v_t_lo, v_fmt),
          v_hi = DATE_FORMAT(v_t_hi, v_fmt);
    END IF;
  ELSE
    SELECT name, lower_text, upper_text INTO v_name, v_lo, v_hi
      FROM _partition_bounds
     WHERE NOT is_pmax AND (lower_i IS NULL OR lower_i <= v_i) AND v_i < upper_i;
    IF v_name IS NOT NULL THEN
      SET v_exists = 1;
    ELSE
      SET v_i_last = (SELECT MAX(upper_i) FROM _partition_bounds WHERE NOT is_pmax),
          v_i_lo = v_i_last + ((v_i - v_i_last) DIV v_n) * v_n,
          v_name = CONCAT('p', v_i_lo),
          v_lo = CAST(v_i_lo AS CHAR),
          v_hi = CAST(v_i_lo + v_n AS CHAR);
    END IF;
  END IF;

  CALL _tz_leave(v_old_tz);
  DROP TEMPORARY TABLE IF EXISTS partman_result;
  CREATE TEMPORARY TABLE partman_result (
    partition_name   VARCHAR(64) NOT NULL,
    lower_bound      VARCHAR(40) NULL,
    upper_bound      VARCHAR(40) NULL,
    partition_exists TINYINT NOT NULL
  );
  INSERT INTO partman_result VALUES (v_name, v_lo, v_hi, v_exists);
  CALL _emit_result(NULL);
END$$

DELIMITER ;
