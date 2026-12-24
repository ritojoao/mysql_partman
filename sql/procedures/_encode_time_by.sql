DROP PROCEDURE IF EXISTS _encode_time_by;

DELIMITER $$

-- An instant p_t to the text of a partition bound (OUT p_txt) for a partition method that is given, not read from
-- part_config: _create_partition needs it before the configuration row exists, _encode_time calls it with the row.
--   built-in methods   what _time_to_bound gives for p_method, p_epoch and p_ctype (p_encoder is ignored)
--   range_columns_custom  the value that the user function p_encoder ('schema.function', checked by
--                      _check_time_codec) returns for p_t, as a bound: quoted for a CHAR/VARCHAR column, the plain
--                      integer for an integer column. The instant is UTC. A NULL result is an error.
-- The function is called through dynamic SQL, which is why this is a procedure. The name is quoted part by part with
-- _qi; the instant goes in as a quoted literal.
CREATE PROCEDURE _encode_time_by(IN p_method VARCHAR(32), IN p_epoch VARCHAR(16), IN p_ctype VARCHAR(16),
                                 IN p_encoder VARCHAR(140), IN p_t DATETIME, OUT p_txt VARCHAR(40))
BEGIN
  IF p_method = 'range_columns_custom' THEN
    IF p_t IS NULL THEN
      SET p_txt = NULL;
    ELSE
      -- checked again before every call: the function can be replaced after create_partition, and an INVOKER body
      -- would run with the rights of the partman definer. A check and a call are not atomic.
      IF NOT EXISTS (SELECT 1 FROM information_schema.ROUTINES
                      WHERE ROUTINE_SCHEMA = SUBSTRING_INDEX(p_encoder, '.', 1)
                        AND (@@lower_case_table_names <> 0
                             OR CAST(ROUTINE_SCHEMA AS BINARY) = CAST(SUBSTRING_INDEX(p_encoder, '.', 1) AS BINARY))
                        AND ROUTINE_NAME = SUBSTRING_INDEX(p_encoder, '.', -1) AND ROUTINE_TYPE = 'FUNCTION'
                        AND SECURITY_TYPE = 'DEFINER') THEN
        CALL _fail('time_encoder must be SQL SECURITY DEFINER');
      END IF;
      SET @partman_cv = NULL;
      SET @partman_q = CONCAT('SELECT ', _qi(SUBSTRING_INDEX(p_encoder, '.', 1)), '.', _qi(SUBSTRING_INDEX(p_encoder, '.', -1)),
                              '(', QUOTE(DATE_FORMAT(p_t, '%Y-%m-%d %H:%i:%s')), ') INTO @partman_cv');
      PREPARE partman_q FROM @partman_q;
      EXECUTE partman_q;
      DEALLOCATE PREPARE partman_q;
      IF @partman_cv IS NULL THEN
        CALL _fail('time_encoder returned NULL');
      END IF;
      -- p_txt holds 38 characters and two quotes; a longer value would be cut silently
      IF CHAR_LENGTH(CAST(@partman_cv AS CHAR)) > 38 THEN
        CALL _fail('time_encoder returned more than 38 characters');
      END IF;
      -- quoting can add escape characters
      IF p_ctype IN ('char', 'varchar') AND CHAR_LENGTH(QUOTE(CAST(@partman_cv AS CHAR))) > 40 THEN
        CALL _fail('time_encoder text does not fit 40 characters once quoted');
      END IF;
      SET p_txt = IF(p_ctype IN ('char', 'varchar'), QUOTE(CAST(@partman_cv AS CHAR)), CAST(@partman_cv AS CHAR));
    END IF;
  ELSE
    SET p_txt = _time_to_bound(p_t, p_method, p_epoch, p_ctype);
  END IF;
END$$

DELIMITER ;
