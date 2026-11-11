DROP PROCEDURE IF EXISTS _check_time_codec;

DELIMITER $$

-- Check a custom time encoder and decoder before a table is created with them (method range_columns_custom).
-- p_encoder and p_decoder are 'schema.function'; p_ctype is the DATA_TYPE and p_coltype the COLUMN_TYPE of the
-- control column (for the length of a CHAR/VARCHAR and for unsigned). Errors:
--   - both names must be given, each as schema.function, with only the characters of a plain identifier
--   - each must exist as a FUNCTION, be DETERMINISTIC and take exactly one parameter
--   - the encoder must return a plain integer (integer column) or text of at most 38 characters from
--     [0-9A-Za-z_.:-] (CHAR/VARCHAR column), so that quoting a bound and reading it back is exact
--   - every sampled value must fit the control column: text no longer than the column, an integer inside the
--     range of the column type (tinyint to bigint, signed or unsigned)
--   - on a fixed set of instants (UTC, whole seconds) the bounds must be strictly increasing, and the decoder must
--     give back the instant the encoder was given (round trip). A sample, not a proof: a function that breaks the
--     order between the samples passes. Text must increase both byte by byte and with letter case folded, so the
--     order holds under a binary and under a case-insensitive collation of the column
-- Each user function is called through _encode_time_by and _decode_value_by (dynamic SQL).
CREATE PROCEDURE _check_time_codec(IN p_encoder VARCHAR(140), IN p_decoder VARCHAR(140), IN p_ctype VARCHAR(16),
                                  IN p_coltype VARCHAR(64))
BEGIN
  DECLARE v_i INT DEFAULT 0;
  DECLARE v_k, v_len INT;
  DECLARE v_min, v_max DECIMAL(20, 0);
  DECLARE v_t, v_back DATETIME;
  DECLARE v_txt, v_prev VARCHAR(40);
  DECLARE v_raw VARCHAR(140);
  DECLARE v_is_text TINYINT;

  IF p_encoder IS NULL OR p_decoder IS NULL THEN
    CALL _fail('time_encoder and time_decoder go together');
  END IF;

  -- encoder first, then decoder: same checks
  SET v_i = 1;
  WHILE v_i <= 2 DO
    SET v_raw = IF(v_i = 1, p_encoder, p_decoder);
    IF v_raw NOT REGEXP '^[0-9A-Za-z_$]{1,64}[.][0-9A-Za-z_$]{1,64}$' THEN
      CALL _fail(CONCAT(IF(v_i = 1, 'time_encoder', 'time_decoder'), ' must be schema.function'));
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.ROUTINES
                    WHERE ROUTINE_SCHEMA = SUBSTRING_INDEX(v_raw, '.', 1)
                      AND ROUTINE_NAME = SUBSTRING_INDEX(v_raw, '.', -1) AND ROUTINE_TYPE = 'FUNCTION') THEN
      CALL _fail(CONCAT(IF(v_i = 1, 'time_encoder', 'time_decoder'), ' is not a function: ', v_raw));
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.ROUTINES
                    WHERE ROUTINE_SCHEMA = SUBSTRING_INDEX(v_raw, '.', 1)
                      AND ROUTINE_NAME = SUBSTRING_INDEX(v_raw, '.', -1) AND ROUTINE_TYPE = 'FUNCTION'
                      AND IS_DETERMINISTIC = 'YES') THEN
      CALL _fail(CONCAT(IF(v_i = 1, 'time_encoder', 'time_decoder'), ' must be DETERMINISTIC'));
    END IF;
    IF (SELECT COUNT(*) FROM information_schema.PARAMETERS
         WHERE SPECIFIC_SCHEMA = SUBSTRING_INDEX(v_raw, '.', 1)
           AND SPECIFIC_NAME = SUBSTRING_INDEX(v_raw, '.', -1) AND ROUTINE_TYPE = 'FUNCTION'
           AND ORDINAL_POSITION > 0) <> 1 THEN
      CALL _fail(CONCAT(IF(v_i = 1, 'time_encoder', 'time_decoder'), ' must take one parameter'));
    END IF;
    SET v_i = v_i + 1;
  END WHILE;

  SET v_is_text = p_ctype IN ('char', 'varchar');
  IF v_is_text THEN
    -- CHARACTER_MAXIMUM_LENGTH, from char(n) or varchar(n)
    SET v_len = CAST(SUBSTRING_INDEX(SUBSTRING_INDEX(p_coltype, '(', -1), ')', 1) AS UNSIGNED);
  ELSE
    SET v_k = FIELD(p_ctype, 'tinyint', 'smallint', 'mediumint', 'int', 'bigint');
    IF p_coltype LIKE '%unsigned%' THEN
      SET v_min = 0,
          v_max = CAST(ELT(v_k, '255', '65535', '16777215', '4294967295', '18446744073709551615') AS DECIMAL(20, 0));
    ELSE
      SET v_min = CAST(ELT(v_k, '-128', '-32768', '-8388608', '-2147483648', '-9223372036854775808') AS DECIMAL(20, 0)),
          v_max = CAST(ELT(v_k, '127', '32767', '8388607', '2147483647', '9223372036854775807') AS DECIMAL(20, 0));
    END IF;
  END IF;
  SET v_prev = NULL;
  SET v_i = 0;
  WHILE v_i < 5 DO
    SET v_t = ELT(v_i + 1, '2000-01-01 00:00:00', '2009-02-13 23:31:30', '2020-06-15 12:34:56',
                  '2024-02-29 23:59:59', '2038-01-19 03:14:07');
    CALL _encode_time_by('range_columns_custom', 'none', p_ctype, p_encoder, v_t, v_txt);
    SET v_raw = IF(v_is_text, SUBSTRING(v_txt, 2, CHAR_LENGTH(v_txt) - 2), v_txt);
    IF v_is_text THEN
      IF v_raw NOT REGEXP '^[0-9A-Za-z_.:-]{1,38}$' THEN
        CALL _fail('time_encoder text must be 1-38 of 0-9 A-Z a-z _ . : -');
      END IF;
    ELSEIF v_raw NOT REGEXP '^-?[0-9]{1,20}$' THEN
      CALL _fail('time_encoder must return an integer');
    END IF;

    -- the value must fit the control column: text no longer than the column, an integer inside the type's range
    IF v_is_text THEN
      IF CHAR_LENGTH(v_raw) > v_len THEN
        CALL _fail('time_encoder value does not fit the column');
      END IF;
    ELSE
      IF CAST(v_raw AS DECIMAL(20, 0)) < v_min OR CAST(v_raw AS DECIMAL(20, 0)) > v_max THEN
        CALL _fail('time_encoder value does not fit the column');
      END IF;
    END IF;

    CALL _decode_value_by('range_columns_custom', 'none', p_decoder, v_raw, v_back);
    IF v_back <> v_t THEN
      CALL _fail(CONCAT('round trip failed at ', v_t));
    END IF;

    IF v_prev IS NOT NULL THEN
      IF v_is_text THEN
        IF CAST(v_raw AS BINARY) <= CAST(v_prev AS BINARY)
           OR CAST(UPPER(v_raw) AS BINARY) <= CAST(UPPER(v_prev) AS BINARY) THEN
          CALL _fail(CONCAT('time_encoder is not increasing at ', v_t));
        END IF;
      ELSEIF CAST(v_raw AS DECIMAL(20, 0)) <= CAST(v_prev AS DECIMAL(20, 0)) THEN
        CALL _fail(CONCAT('time_encoder is not increasing at ', v_t));
      END IF;
    END IF;
    SET v_prev = v_raw;
    SET v_i = v_i + 1;
  END WHILE;
END$$

DELIMITER ;
