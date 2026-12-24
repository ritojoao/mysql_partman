DROP PROCEDURE IF EXISTS _decode_value_by;

DELIMITER $$

-- A value of the control column, as text (a partition bound without its quotes, or MIN/MAX of the column), to an
-- instant (OUT p_t) for a partition method that is given, not read from part_config: _create_partition needs it
-- before the configuration row exists, _decode_value and _decode_bounds call it with the row.
--   built-in methods   what _value_to_time gives for p_method and p_epoch (p_decoder is ignored)
--   range_columns_custom  what the user function p_decoder ('schema.function', checked by _check_time_codec) returns
--                      for the value, cut to whole seconds. The instant is UTC. A NULL result for a value is an error.
-- NULL for NULL. The function is called through dynamic SQL, which is why this is a procedure. The name is quoted part
-- by part with _qi; the value goes in as a quoted literal.
CREATE PROCEDURE _decode_value_by(IN p_method VARCHAR(32), IN p_epoch VARCHAR(16), IN p_decoder VARCHAR(140),
                                  IN p_val VARCHAR(64), OUT p_t DATETIME)
BEGIN
  IF p_method = 'range_columns_custom' THEN
    IF p_val IS NULL THEN
      SET p_t = NULL;
    ELSE
      -- checked again before every call: the function can be replaced after create_partition, and an INVOKER body
      -- would run with the rights of the partman definer. A check and a call are not atomic.
      IF NOT EXISTS (SELECT 1 FROM information_schema.ROUTINES
                      WHERE ROUTINE_SCHEMA = SUBSTRING_INDEX(p_decoder, '.', 1)
                        AND (@@lower_case_table_names <> 0
                             OR CAST(ROUTINE_SCHEMA AS BINARY) = CAST(SUBSTRING_INDEX(p_decoder, '.', 1) AS BINARY))
                        AND ROUTINE_NAME = SUBSTRING_INDEX(p_decoder, '.', -1) AND ROUTINE_TYPE = 'FUNCTION'
                        AND SECURITY_TYPE = 'DEFINER') THEN
        CALL _fail('time_decoder must be SQL SECURITY DEFINER');
      END IF;
      SET @partman_cd = NULL;
      SET @partman_q = CONCAT('SELECT ', _qi(SUBSTRING_INDEX(p_decoder, '.', 1)), '.', _qi(SUBSTRING_INDEX(p_decoder, '.', -1)),
                              '(', QUOTE(p_val), ') INTO @partman_cd');
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
      IF @partman_cd IS NULL THEN
        CALL _fail('time_decoder returned NULL');
      END IF;
      -- A zero or partial date ('0000-00-00 ...') raises 1292 under strict mode; it is an invalid datetime here too.
      BEGIN
        DECLARE CONTINUE HANDLER FOR 1292, 1411 SET p_t = NULL;
        SET p_t = NULL;
        SET p_t = TIMESTAMPADD(MICROSECOND, -MICROSECOND(@partman_cd), @partman_cd);
      END;
      IF p_t IS NULL OR YEAR(p_t) = 0 OR MONTH(p_t) = 0 OR DAYOFMONTH(p_t) = 0 THEN
        CALL _fail('time_decoder returned an invalid datetime');
      END IF;
    END IF;
  ELSE
    SET p_t = _value_to_time(p_val, p_method, p_epoch);
  END IF;
END$$

DELIMITER ;
