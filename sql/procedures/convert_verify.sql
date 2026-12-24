DROP PROCEDURE IF EXISTS convert_verify;

DELIMITER $$

-- Compare a plain table being converted (p_source, the one that becomes <t>_old) with the partitioned table
-- that is filled from it (p_new, managed): row count and a row checksum. Reads only, changes no table and no
-- part_config row, logs one row in part_log (action convert_verify, status ok or error).
-- Options, all optional:
--   checksum          true (default) = also compare a checksum, SUM(CRC32 of the columns) over each side; false = count only
--   checksum_columns  JSON array of column names to checksum (default: the first 16 columns of p_source)
--   where             a condition on both tables, for example "created_at < '2026-11-14'" to compare only the part
--                     copied up to D-1 while the source still takes writes
--   strict            true (default) = raise 'partman: verification failed: row_count|checksum: ...' when they differ;
--                     false = only return the result
-- Result set and partman.partman_result, one row: rows_source, rows_new, checksum_source, checksum_new
-- (NULL without checksum), ok (1 or 0), message.
-- Refuses ('partman: ...') the same table twice, a p_new that is not managed, a missing table and tables
-- whose columns differ.
CREATE PROCEDURE convert_verify(IN p_source VARCHAR(261), IN p_new VARCHAR(261), IN p_options JSON)
BEGIN
  DECLARE v_id INT UNSIGNED;
  DECLARE v_ss, v_st, v_ns, v_nt VARCHAR(64);
  DECLARE v_val JSON;
  DECLARE v_where, v_expr TEXT;
  DECLARE v_name VARCHAR(64);
  DECLARE v_strict, v_cks, v_ok TINYINT;
  DECLARE v_rs, v_rn BIGINT;
  DECLARE v_cs, v_cn DECIMAL(40,0);
  DECLARE v_msg TEXT;
  DECLARE v_i, v_n INT;

  CALL _option_keys(p_options, 'checksum,checksum_columns,where,strict');
  CALL _option_bool(p_options, 'checksum', 1, FALSE, v_cks);
  CALL _option_bool(p_options, 'strict', 1, FALSE, v_strict);
  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.where') THEN
    SET v_val = JSON_EXTRACT(p_options, '$.where');
    IF JSON_TYPE(v_val) = 'STRING' AND CHAR_LENGTH(JSON_UNQUOTE(v_val)) <= 2000 THEN
      SET v_where = JSON_UNQUOTE(v_val);
    ELSEIF JSON_TYPE(v_val) <> 'NULL' THEN
      CALL _fail('option where must be a string of at most 2000 characters');
    END IF;
  END IF;

  CALL _split_name(p_source, v_ss, v_st);
  CALL _split_name(p_new, v_ns, v_nt);
  IF v_st IS NULL OR v_nt IS NULL THEN
    CALL _fail('table names must be schema.table');
  END IF;
  IF v_ss = v_ns AND v_st = v_nt THEN
    CALL _fail('source and new table are the same table');
  END IF;
  SET v_id = _config_id(p_new);
  IF v_id IS NULL THEN
    CALL _fail(CONCAT('not managed: ', COALESCE(p_new, 'NULL')));
  END IF;
  IF NOT _convert_exists(v_ss, v_st) THEN
    CALL _fail(CONCAT('table not found: ', p_source));
  END IF;
  IF NOT _convert_exists(v_ns, v_nt) THEN
    CALL _fail(CONCAT('table not found: ', p_new));
  END IF;
  IF _convert_column_diff(v_ss, v_st, v_ns, v_nt) > 0 THEN
    CALL _fail('the two tables do not have the same columns');
  END IF;

  IF p_options IS NOT NULL AND JSON_CONTAINS_PATH(p_options, 'one', '$.checksum_columns')
     AND JSON_TYPE(JSON_EXTRACT(p_options, '$.checksum_columns')) <> 'NULL' THEN
    SET v_val = JSON_EXTRACT(p_options, '$.checksum_columns');
    IF JSON_TYPE(v_val) <> 'ARRAY' OR JSON_LENGTH(v_val) NOT BETWEEN 1 AND 64 THEN
      CALL _fail('option checksum_columns must be a JSON array of 1 to 64 column names');
    END IF;
    SET v_n = JSON_LENGTH(v_val), v_i = 0, v_expr = '';
    WHILE v_i < v_n DO
      IF JSON_TYPE(JSON_EXTRACT(v_val, CONCAT('$[', v_i, ']'))) <> 'STRING' THEN
        CALL _fail('option checksum_columns must be a JSON array of column names');
      END IF;
      SET v_name = JSON_UNQUOTE(JSON_EXTRACT(v_val, CONCAT('$[', v_i, ']')));
      IF NOT EXISTS (SELECT 1 FROM information_schema.COLUMNS
                      WHERE TABLE_SCHEMA = v_ss AND TABLE_NAME = v_st AND COLUMN_NAME = v_name) THEN
        CALL _fail(CONCAT('checksum column not found: ', v_name));
      END IF;
      SET v_expr = CONCAT(v_expr, IF(v_i = 0, '', ','), 'IFNULL(',
        (SELECT IF(DATA_TYPE IN ('binary', 'varbinary', 'tinyblob', 'blob', 'mediumblob', 'longblob'),
                   CONCAT('HEX(', _qi(v_name), ')'), CONCAT('CAST(', _qi(v_name), ' AS CHAR)'))
           FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = v_ss AND TABLE_NAME = v_st AND COLUMN_NAME = v_name),
        ', ''<null>'')');
      SET v_i = v_i + 1;
    END WHILE;
  END IF;

  CALL _convert_verify_core(v_id, v_ss, v_st, v_ns, v_nt, v_expr, v_where, v_cks, v_rs, v_rn, v_cs, v_cn, v_ok, v_msg);

  DROP TEMPORARY TABLE IF EXISTS partman_result;
  CREATE TEMPORARY TABLE partman_result (
    rows_source     BIGINT NOT NULL,
    rows_new        BIGINT NOT NULL,
    checksum_source DECIMAL(40,0) NULL,
    checksum_new    DECIMAL(40,0) NULL,
    ok              TINYINT NOT NULL,
    message         TEXT NULL
  );
  INSERT INTO partman_result VALUES (v_rs, v_rn, v_cs, v_cn, v_ok, v_msg);
  IF NOT v_ok AND v_strict THEN
    CALL _fail(CONCAT('verification failed: ', v_msg));
  END IF;
  CALL _emit_result(NULL);
END$$

DELIMITER ;
